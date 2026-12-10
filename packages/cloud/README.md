# EYG Cloud

A place to run EYG code away from your local machine

## Local development

Run PostgreSQL and S3-compatible storage locally with Docker Compose, while
running Gleam on the host. See [CONTRIBUTING.md](./CONTRIBUTING.md) for setup,
storage checks, and resetting local data.

## Terminal interface

The `cloud_client` package is a terminal interface that runs in the browser, built with etui and lustre.
It only uses the API, the token is kept in the browser.

- Sign in, or make an account.
- The boxes of the organisation: `n` makes a box, `s` shows the organisation's secrets and `o` signs out.
- In a box: `t` opens a new terminal, `a` a new chat and `f` shows the files.
  A terminal is attached when its first code runs and a chat starts when its first message is sent.
- Files: `↑↓` or `j k` move, `enter`, `→` or `l` opens, `←` or `h` goes up, `g` and `G` go to the top and bottom,
  a letter jumps to the next entry starting with it and `~` returns to the root. A web page is shown beside the files.
- A terminal: `enter` runs the draft, `shift+enter` starts a new line, `↑` with nothing written recalls earlier code,
  `tab` switches to the structural editor and `ctrl+x` halts what is running.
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
# optional, the hub packages are pulled from, default to https://eyg.run
EYG_ORIGIN=https://eyg.run
# optional, default to 8080
PORT=8080
# optional, the llm chats are with is Ollama's cloud with a key, or an Ollama at an origin
OLLAMA_API_KEY=
OLLAMA_ORIGIN=
OLLAMA_MODEL=
```

The service does not apply migrations, it does not have the credentials to change the schema.
Apply them as in [CONTRIBUTING.md](./CONTRIBUTING.md).

## Event bindings

Each Discord channel has a chat and a terminal in a box, named after the channel, so a conversation continues after a restart.
Slack sessions and triggers still keep their own MFS root and agent history in memory, scoped to a workspace/channel.

The sessions process loads `policy.eyg` from the working directory at startup.
Direct code, agent tools, and triggers use this policy.

## Secrets

Secrets are per organisation, code in any of its boxes reads them with the `Env` effect.
Values are sealed with a key derived from `SECRET_KEY_BASE` before they are stored, changing it means setting the secrets again.

## Terminals

A terminal is attached to a box and runs the code sent to it one piece at a time.
Code is sent after a cursor, the sequence of the last event of the terminal the caller has seen, code sent after an older cursor is rejected.
Submitting code replies `202 Accepted` with the sequence of its event as soon as the code is recorded, it then runs in the terminal's process.
`GET /terminals/:id/events` streams the events of a terminal as server sent events, after the `Last-Event-ID` header or the `after` query parameter.
The browser client reads the stream with `fetch`, an `EventSource` cannot send the token in a header.
Each terminal has one process, kept in a registry under the application's supervisor and started when it is first used.
Code that ends with assignments leaves its variables for the code sent after it.
Its events record the code and the responses to its requests, the variables are found by running earlier code again with the recorded responses.
Packages must be pinned to a version and module, `@name:version:cid`, they are found on the hub when code is checked.

## Chats

A chat with an llm about a box starts with the first message sent to it.
The llm's tool calls run at the same time, each in a terminal of its own in the box.
A chat has no process, whoever sends a message to a chat that has replied asks the llm until it replies again, see `cloud/assistance.gleam`.

## Schedules

A named box runs code on a schedule from its configuration, the `/_box/config.eyg` module,
so schedules are made and changed by writing that file and the box only accepts them if they type check.
Each field of `schedules` is a schedule, with a `cron` expression in UTC and a `run` function called with an empty record.

```eyg
{schedules: {hacker_news: {cron: "7 8 * * *", run: import "../hn.eyg"}}}
```

Each run is the code of a terminal of its own in the box, named by the schedule and the time of the run.
A schedule first runs the next time its cron expression matches, a run missed while the service was stopped runs once when it starts again.
See `cloud/compute/schedule.gleam`.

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
A message to the bot goes to the channel's chat, fenced code is submitted to the channel's terminal.
The scheduled check-in to a `#noise` channel is a demo, it only runs when `DISCORD_NOISE` is set.

#### Storage

Messages retain the complete Discord object, including attachment metadata and
URLs; attachments are not downloaded. Message IDs (snowflakes) remain strings
to avoid losing precision. Ordering and cursor positions are per channel.

#### Notes

Rate limits return HTTP 429 with a `retry_after` delay in seconds https://discord.com/developers/docs/topics/rate-limits
