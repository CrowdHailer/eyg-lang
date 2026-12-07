import argv
import bucket/get_object
import bucket/list_objects
import cigogne
import cloud/compute/execute
import cloud/config
import cloud/discord/api/client as discord
import cloud/file_system
import cloud/old
import cloud/schedule
import cloud/schedules
import cloud/session
import cloud/slack/api/client
import cloud/slack/api/schema
import cloud/storage/blobs
import cloud/storage/blobs/s3
import cloud/storage/db/migrations
import cloud/storage/db/pool
import cloud/system
import envoy
import eyg/hub/cache
import gleam/bit_array
import gleam/dict
import gleam/dynamic/decode
import gleam/erlang/process
import gleam/int
import gleam/io
import gleam/json
import gleam/list
import gleam/result
import gleam/string
import multiformats/cid/v1
import ogre/origin
import pog
import simplifile
import touch_grass/source
import unixfs/mfs

pub fn main() {
  do_main(argv.load().arguments)
}

fn do_main(args) {
  case args {
    ["db", "query", sql] -> {
      let query = pog.query(sql) |> pog.returning(decode.dynamic)
      case pog.execute(query, db_conn()) {
        Ok(returned) -> io.println(string.inspect(returned))
        Error(reason) -> io.println_error(string.inspect(reason))
      }
    }
    ["migrate"] -> {
      migrations.apply_all(db_conn())
      |> result.map_error(cigogne.print_error)
      |> result.unwrap(Nil)
    }
    ["migrate", count] -> {
      let assert Ok(count) = int.parse(count)
      migrations.apply_n(db_conn(), count)
      |> result.map_error(cigogne.print_error)
      |> result.unwrap(Nil)
    }
    ["rollback", count] -> {
      let assert Ok(count) = int.parse(count)
      migrations.rollback_n(db_conn(), count)
      |> result.map_error(cigogne.print_error)
      |> result.unwrap(Nil)
      Nil
    }
    ["blobs", ..rest] -> {
      let assert Ok(config) = config.bucket()
      case rest {
        ["list"] -> {
          case s3.list(config) {
            Ok(list_objects.ListObjectsResult(contents:, ..)) -> {
              list.each(contents, fn(object) {
                io.println(
                  object.key
                  <> " size: "
                  <> { int.to_string(object.size) |> string.pad_end(5, " ") }
                  <> " last_modified: "
                  <> object.last_modified,
                )
              })
            }
            Error(reason) -> io.println_error(string.inspect(reason))
          }
        }
        ["get", key] -> {
          case s3.get(config, key) {
            Ok(get_object.Found(content)) ->
              io.println(int.to_string(bit_array.byte_size(content)))
            Error(reason) -> io.println_error(string.inspect(reason))
            Ok(get_object.NotFound) -> io.println_error("not found")
          }
        }
        _ -> io.println("unknown bucket action")
      }
    }
    ["box", "run", script, ..files] -> box_run(script, files)
    ["cron", name] -> {
      let assert Ok(config) = config.bucket()
      let #(state, llm) = old.setup(config)
      let assert Ok(#(schedules, state)) = schedules.load(state)
      let assert Ok(runtime) = schedule.runtime(state)
      let assert Ok(sessions) =
        session.start(state.origin, llm, state.secrets, state.blobs)
      let #(outcome, _) =
        schedule.trigger_named(schedules, name, sessions.data, runtime)
      case outcome {
        Error(reason) -> io.println_error(reason)
        Ok(Nil) -> {
          let reply = process.new_subject()
          // An ordinary code message acts as a barrier after the agent turn.
          process.send(
            sessions.data,
            session.Message("Dev:cron", session.Code("{}"), fn(_) {
              process.send(reply, Nil)
            }),
          )
          case process.receive(reply, 300_000) {
            Ok(Nil) -> io.println("Finished cron action: " <> name)
            Error(_) ->
              panic as { "Timed out waiting for cron action: " <> name }
          }
        }
      }
    }
    ["discord", "messages", channel] -> {
      let assert Ok(token) = envoy.get("DISCORD_BOT_TOKEN")
      let context = discord.Context(token, system.fetch)
      case discord.channel_messages(context, channel)(identity) {
        Ok(messages) ->
          list.each(messages, fn(message) {
            io.println(json.to_string(message.data))
          })
        Error(reason) -> io.println_error(string.inspect(reason))
      }
    }
    ["discord", "channels"] -> {
      let assert Ok(token) = envoy.get("DISCORD_BOT_TOKEN")
      let assert Ok(guild) = envoy.get("DISCORD_GUILD_ID")
      let context = discord.Context(token, system.fetch)
      case discord.guild_channels(context, guild)(identity) {
        Ok(channels) ->
          list.each(channels, fn(channel) {
            io.println(channel.id <> " - " <> channel.name)
          })
        Error(reason) -> io.println_error(string.inspect(reason))
      }
    }
    ["discord"] -> {
      let assert Ok(token) = envoy.get("DISCORD_BOT_TOKEN")
      let context = discord.Context(token, system.fetch)
      case discord.current_user(context)(identity) {
        Ok(user) -> io.println("access as bot: " <> user.username)
        Error(reason) -> io.println_error(string.inspect(reason))
      }
    }
    ["slack", "messages", channel] -> {
      let assert Ok(token) = envoy.get("SLACK_BOT_TOKEN")
      let context = client.Context(token, system.fetch)
      case client.conversations_history(context, channel)(identity) {
        Ok(messages) ->
          list.each(messages, fn(message) {
            io.println(json.to_string(message.data))
          })
        Error(reason) -> io.println_error(string.inspect(reason))
      }
    }
    ["slack", "channels"] -> {
      let assert Ok(token) = envoy.get("SLACK_BOT_TOKEN")
      let context = client.Context(token, system.fetch)
      case client.conversations_list(context)(identity) {
        Ok(channels) -> {
          let #(yes, no) =
            list.partition(channels, fn(channel) { channel.is_member })
          list.each(yes, fn(channel) {
            io.println(channel.name <> " - " <> "joined")
          })
          list.each(no, fn(channel) {
            io.println(channel.name <> " - " <> "not joined")
          })
        }
        Error(reason) -> io.println_error(string.inspect(reason))
      }
    }
    // check that slack access is available from the env variables.
    ["slack"] -> {
      let assert Ok(token) = envoy.get("SLACK_BOT_TOKEN")
      let context = client.Context(token, system.fetch)
      case client.auth_test(context)(identity) {
        Ok(schema.Identity(team:, ..)) -> io.println("access to team: " <> team)
        Error(reason) -> io.println_error(string.inspect(reason))
      }
    }
    _ ->
      io.println(
        "Usage: gleam dev db query <sql> | gleam dev box run <script.eyg> [<host-file>:<box-path>]... | gleam dev blobs check | gleam dev blobs list | gleam dev blobs get <cid> | gleam dev cron <name> | gleam dev slack | gleam dev slack channels | gleam dev slack messages <channel-id> | gleam dev discord | gleam dev discord channels | gleam dev discord messages <channel-id>",
      )
  }
}

/// Copy host files into a new box file system, then run a script against it with policy.eyg.
fn box_run(script: String, files: List(String)) {
  let assert Ok(bucket) = config.bucket()
  let store = blobs.new(bucket, "dev")
  let run = fn(effect) { run_blobs(store, effect) }
  let run_files = fn(effect) { run_blobs(store, effect) }
  let root =
    list.fold(files, run(file_system.empty()), fn(root, file) {
      let assert Ok(#(host, path)) = string.split_once(file, ":")
      let assert Ok(contents) = simplifile.read_bits(host)
      let assert [_, ..parents] = string.split(path, "/") |> list.reverse
      let parent = "/" <> string.join(list.reverse(parents), "/")
      let assert Ok(root) = run_files(file_system.make_directory(root, parent))
      let assert Ok(root) = run_files(file_system.write(root, path, contents))
      let cid = mfs.identify(mfs.File(contents)).cid
      io.println_error(path <> " " <> v1.to_string(cid))
      root
    })
  let state =
    execute.State(
      origin: origin.http("localhost"),
      cache: cache.ready(),
      secrets: dict.new(),
      blobs: store,
    )
  let assert Ok(policy) = simplifile.read("policy.eyg")
  let #(policy, state) =
    execute.load_policy(
      policy,
      source.Host("policy.eyg"),
      state,
      execute.template(),
    )
  let assert Ok(policy) = policy
  let assert Ok(code) = simplifile.read(script)
  let #(outcome, _state, root, _output) =
    execute.run(code, state, policy, root, fn(output) {
      case output {
        execute.StandardOut(text) -> io.print(text)
        execute.StandardError(text) -> io.print_error(text)
      }
    })
  case outcome {
    Ok(value) -> io.println_error("=> " <> value)
    Error(reason) -> io.println_error("error: " <> reason)
  }
  io.println_error("box root " <> v1.to_string(root))
}

fn run_blobs(store, effect) {
  let assert Ok(value) = blobs.run(store, effect)
  value
}

fn identity(x) {
  x
}

fn db_conn() {
  let assert Ok(postgres) = config.postgres()
  let name = process.new_name("dev_db")
  let assert Ok(_) = pool.start(name, postgres)
  pog.named_connection(name)
}
