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
- In a box: `t` opens a new terminal, `a` a new chat with a model of the organisation's first provider and one of the box's policies, and `f` shows the files.
  A terminal is attached when its first code runs and a chat starts when its first message is sent.
- Files: `↑↓` or `j k` move, `enter`, `→` or `l` opens, `←` or `h` goes up, `g` and `G` go to the top and bottom,
  a letter jumps to the next entry starting with it and `~` returns to the root.
- A terminal: `enter` runs the draft, `shift+enter` starts a new line, `↑` with nothing written recalls earlier code,
  `ctrl+x` halts what is running and `ctrl+r` reads the terminal again to show what it returned.
- A chat: `enter` sends once the chat has replied, `ctrl+x` cancels the reply.

## Sessions

A session is a shell session and/or agent session with persistent state and file system.
External messages get routed to sessions to keep isolation.
We do not yet solve inter session communication.

Each session ID retains its own MFS root and agent history in memory. Slack
sessions are scoped to a workspace/channel and Discord sessions to a guild/channel.

The sessions process loads `policy.eyg` from the working directory at startup.
Direct code, agent tools, and triggers use this policy.

## Secrets

Secrets are per organisation, code in any of its boxes reads them with the `Env` effect.
Values are sealed with a key derived from `SECRET_KEY_BASE` before they are stored, changing it means setting the secrets again.
`PUT /secrets/:name` stores the sealed value in the `secrets` table and records its name and ID in the organisation event log.
Replacing a secret or calling `DELETE /secrets/:name` clears the previous sealed value from that table.

## Providers

An organisation's llm providers are set with `PUT /providers/:name`, listed with `GET /providers` and removed with `DELETE /providers/:name`.
A provider is an Ollama server or Mistral, with a model, its key is the organisation's secret that it names.

## Terminals

API terminals live in memory and close after 30 minutes idle. The idle period
starts when a terminal opens or a code run ends. Status and history polling do
not reset it.

| Request | Response |
| --- | --- |
| `POST /boxes/:id/terminals` | `201` with `{id, box, cursor}` |
| `GET /boxes/:id/terminals` | `200` with `{ids}` for this organisation and box |
| `GET /terminals/:id` | `200` with `{working, cursor}` |
| `GET /terminals/:id/turns?offset=N` | `200` with `{turns: [...]}`, oldest first, skipping the first `N` turns (default `0`) |
| `POST /terminals/:id/submissions` with `{cursor, code}` | `202` when accepted |
| `POST /terminals/:id/halt` | `204` |

Pass the returned cursor when submitting code. Ephemeral workers currently report `0` and reject new work while busy (`409`). Invalid code returns `422`. A terminal belonging to another organisation is treated as missing (`404`).

## Chats

A chat is about a box, with a model of one of the organisation's llm providers and one of the box's policies.
A chat's events are recorded with the events of the organisation, its worker is started from them when the chat is used after the service restarted.
A reply that had not finished is continued, the llm is told a tool call that had not returned was stopped rather than running it again.
The llm's reply is streamed, the text so far is in the chat's status.
Each tool call runs in a new ephemeral terminal of the box, with the chat's policy as it is when the call is made.
A client with a policy can only start a chat with its own policy.
The chat replies to one message at a time, a message sent while it is replying is rejected (`409`).

| Request | Response |
| --- | --- |
| `POST /boxes/:id/chats` with `{provider, model, policy}` | `201` with `{id, box}`, `422` if the provider or policy is not there |
| `GET /boxes/:id/chats` | `200` with `{ids}`, the most recently started first |
| `GET /chats/:id` | `200` with `{replying, streaming, terminal, failure}`, `terminal` is that of the latest tool call |
| `GET /chats/:id/messages?offset=N` | `200` with `{messages: [...]}`, oldest first, in the shape OpenAI uses |
| `POST /chats/:id/messages` with `{message}` | `202` when the chat starts replying |
| `POST /chats/:id/cancel` | `204`, the reply stops and the code running in its terminal is halted |

## Schedules

A named box runs code on a schedule from its configuration, the `/_box/config.eyg` module,
so schedules are made and changed by writing that file and the box only accepts them if they type check.
Each field of `schedules` is a schedule, with a `cron` expression in UTC and a `run` function called with an empty record.

```eyg
{schedules: {hacker_news: {cron: "7 8 * * *", run: import "../hn.eyg"}}}
```

Each run is the code of an ephemeral terminal of its own in the box, it is listed with the terminals of the box.
A schedule first runs the next time its cron expression matches, a run missed while the service was stopped runs once when it starts again.
See `cloud/compute/schedule.gleam`.

## Connections

Data sources that are cached/pulled

## Channels

This [article](https://weli.dev/blog/the-valley-of-webhooks/) discusses the reliability problems of webhooks.
Channels are connections that can start a session/chat etc.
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

#### Storage

Messages retain the complete Discord object, including attachment metadata and
URLs; attachments are not downloaded. Message IDs (snowflakes) remain strings
to avoid losing precision. Ordering and cursor positions are per channel.

#### Notes

Rate limits return HTTP 429 with a `retry_after` delay in seconds https://discord.com/developers/docs/topics/rate-limits
