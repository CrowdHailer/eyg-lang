# EYG Cloud

Fully functional, type safe, durable sandboxed environments.

## Compute

### Box

The root of a single distributed durable type safe file system. 
A box is a single timeline of changes to a file system.
Terminals are scoped to a single box.

### Terminals

API terminals live in memory and close after 30 minutes idle. The idle period
starts when a terminal opens or a code run ends. Status and history polling do
not reset it.

### Artifacts

Publicly available access to the contents of a box directory.
HTML is served in isolated context.

### Secrets

Sensitive values that should not be saved on the file system.
A secret is available in all boxes.

### Policies

Scriptable control to all side effects available on the platform.

### Providers

An organisation's llm providers are set with `PUT /providers/:name`, listed with `GET /providers` and removed with `DELETE /providers/:name`.
A provider is an Ollama server or Mistral, with a model, its key is the organisation's secret that it names.

## Assistance

An LLM/Agent layer built on top of the Box and Terminal abstraction.
A chat gets a single policy and can not run as root.

A user has many policies and owner has all.
Starting a chat picks a specific policy

## Chats

A chat is about a box, with a model of one of the organisation's llm providers and one of the box's policies.
A chat's events are recorded with the events of the organisation, they are what was given to Overlay's chat.
Its worker is started from them when the chat is used after the service restarted.
A reply that had not finished is continued, the llm is told a tool call that had not returned was stopped rather than running it again.
The llm's reply is streamed, the text so far is in the chat's status.
Each tool call runs in a new ephemeral terminal of the box, with the chat's policy as it is when the call is made.
A client with a policy can only start a chat with its own policy.
The chat performs one action at a time, a completion or a tool call, as the CLI's agent does.
A message sent while the chat is replying steers it, the llm is given it with the results of the tool calls it is waiting for.
A follow up is sent once the chat would otherwise stop.
As in the CLI a reply is stopped when an action takes longer than 120s or tool calls fail with the same error three times, the status's `notice` says why.

| Request | Response |
| --- | --- |
| `POST /boxes/:id/chats` with `{provider, model, policy}` | `201` with `{id, box}`, `422` if the provider or policy is not there |
| `GET /boxes/:id/chats` | `200` with `{ids}`, the most recently started first |
| `GET /chats/:id` | `200` with `{replying, streaming, failure, steering, follow_ups, notice}` |
| `GET /chats/:id/messages?offset=N` | `200` with `{messages: [...]}`, oldest first, in the shape OpenAI uses |
| `POST /chats/:id/messages` with `{message}` | `202` when the chat starts replying, or is steered |
| `POST /chats/:id/follow_ups` with `{message}` | `202` when the message is queued, or the chat starts replying |
| `POST /chats/:id/stop` | `200` with the status, the reply stops and the code of its tool call is halted |
| `POST /chats/:id/retry` | `200` with the status, the request of a reply that failed is made again |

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
- A chat has the keys of the CLI's agent: `enter` sends, a message sent while the chat replies steers it, `tab` follows up once it stops,
  `esc` stops the reply or discards one that failed, `ctrl+r` asks again for a reply that failed and `end` jumps to the bottom.
