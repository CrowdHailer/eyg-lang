import cloud/apex/context
import cloud/assistance/channels
import cloud/compute
import cloud/helpers
import cloud/llm
import gleam/dict
import gleam/option.{Some}

const write =
  "perform WriteFile({path: \"/a.txt\", contents: !string_to_binary(\"a\")})"

const read = "perform ReadFile({path: \"/a.txt\", offset: 0, limit: 10})"

fn service() {
  let service = helpers.apex_context()
  context.Context(..service, llms: dict.from_list([#("test", llm.start())]))
}

pub fn channel_conversation_test() {
  let service = service()
  let in = context.assistance(service, _)
  let storage = context.storage(service, helpers.organisation("org"))
  let assert Ok(box) = compute.create_named_box(storage, "home")
  // The channels' organisation is the box's.
  let assert Ok(discord) = channels.new(service.conn, in, box, "test")
  let channel = helpers.organisation("discord")

  // Code keeps the files and scope of earlier code in the channel.
  let assert Ok(Some(Ok("Ok({})"))) =
    channels.deliver(discord, channel, channels.Code(write))
  let assert Ok(Some(Ok("Ok(Binary(1 bytes): YQ==)"))) =
    channels.deliver(discord, channel, channels.Code(read))
  assert Ok(Some(Ok("{}")))
    == channels.deliver(discord, channel, channels.Code("let x = 2\n{}"))
  assert Ok(Some(Ok("3")))
    == channels.deliver(discord, channel, channels.Code("!int_add(x, 1)"))
  // Code that does not type check replies with the reason.
  let assert Ok(Some(Error(_))) =
    channels.deliver(discord, channel, channels.Code("!int_add(x, \"a\")"))

  assert Ok(Some(Ok("hello #1")))
    == channels.deliver(discord, channel, channels.Text("hello"))
  // After a restart the channel talks to the same chat.
  let assert Ok(restarted) = channels.new(service.conn, in, box, "test")
  assert Ok(Some(Ok("again #2")))
    == channels.deliver(restarted, channel, channels.Text("again"))
  let other = helpers.organisation("discord")
  assert Ok(Some(Ok("hi #1")))
    == channels.deliver(restarted, other, channels.Text("hi"))
}

pub fn the_box_must_exist_test() {
  let service = service()
  let assert Error("there is no box gone-box") =
    channels.new(
      service.conn,
      context.assistance(service, _),
      "gone-box",
      "test",
    )
}
