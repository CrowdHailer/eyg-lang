import cloud/compute
import cloud/compute/box
import cloud/file_system
import cloud/helpers
import cloud/storage
import cloud/storage/data/terminals
import cloud/storage/vault
import cloud/system
import eyg/ir/cid as ir_cid
import eyg/ir/dag_json
import eyg/ir/tree as ir
import gleam/bytes_tree
import gleam/dict
import gleam/dynamic/decode
import gleam/erlang/atom
import gleam/erlang/process
import gleam/http/response
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/pair
import gleam/string
import midas/effect
import mist
import multiformats/cid/v1
import ogre/origin
import pog
import unixfs/mfs

pub fn create_box_test() {
  let context = helpers.context()
  let name1 = int.to_base16(int.random(100_000_000))
  let name2 = int.to_base16(int.random(100_000_000))
  let assert Ok(_row) = compute.create_named_box(context, name1)
  let assert Ok(_row) = compute.create_named_box(context, name2)
  let assert Ok([b2, b1]) = compute.list_boxes(context)
  assert Some(name2) == b2.name
  assert Some(name1) == b1.name
}

pub fn read_box_filesystem_test() {
  let context = helpers.context()
  let hub = origin.https("eyg.test")
  let assert Ok(empty) = storage.run(context, file_system.empty())
  let assert Ok(Ok(root)) =
    storage.run(context, file_system.write(empty, "/hello.txt", <<"world">>))

  let assert Ok(row) = compute.create_unnamed_box(context, hub, root)

  let assert Ok(Some(box)) = storage.get_box(context, row.entity_id)
  let assert Some(key) = box.root
  let assert Ok(#(stored, _)) = v1.from_string(key)
  assert stored == root
  assert storage.run(context, file_system.read(stored, "/hello.txt"))
    == Ok(Ok(<<"world">>))

  let other = helpers.context()
  assert storage.get_box(other, row.entity_id) == Ok(None)
  assert compute.create_unnamed_box(other, hub, root)
    == Error(box.Failed("not found"))
  // Even copying the root block must not grant access to the owner's file.
  let assert Ok(directory) = storage.run(context, mfs.Get(root, mfs.Done))
  let assert Ok(_) = storage.run(other, mfs.Put(directory, mfs.Done))
  assert compute.create_unnamed_box(other, hub, root)
    == Error(box.Failed("not found"))
  assert compute.list_boxes(other) == Ok([])
}

pub fn rejects_an_invalid_initial_snapshot_test() {
  let context = helpers.context()
  let assert Ok(empty) = storage.run(context, file_system.empty())
  let assert Ok(Ok(root)) =
    storage.run(
      context,
      file_system.write(empty, "/main.eyg", <<"import \"./missing.eyg\"">>),
    )
  let assert Error(box.Invalid([_, ..])) =
    compute.create_unnamed_box(context, origin.https("eyg.test"), root)
  assert compute.list_boxes(context) == Ok([])
}

pub fn retry_merges_concurrent_valid_edits_test() {
  let context = helpers.context()
  let assert Ok(id) = compute.create_named_box(context, "home")
  let base = compute.Pointer(id, 0)
  let assert Ok(merged) =
    write_while_head_moves(
      context,
      base,
      fn() {
        let assert Ok(_) =
          write(context, origin.https("eyg.test"), base, "other.eyg", "2")
        Nil
      },
      fn(reference) { reference },
    )

  let assert Ok(#(root, <<>>)) = v1.from_string(merged.root)
  let assert Ok(Ok(entries)) =
    storage.run(context, file_system.read_directory(root, "/"))
  assert ["main.eyg", "other.eyg"] == list.map(entries, fn(entry) { entry.0 })
  let assert Ok([latest, _]) = storage.get_box_revisions(context, id)
  assert merged == latest
}

pub fn retry_rechecks_the_new_merge_test() {
  let context = helpers.context()
  let hub = origin.https("eyg.test")
  let assert Ok(id) = compute.create_named_box(context, "home")
  let assert Ok(one) =
    write(context, hub, compute.Pointer(id, 0), "one.eyg", "1")
  let base = compute.Pointer(id, one.seq)

  // Both edits are valid at the same base, but main.eyg needs an integer.
  let assert Error(box.Invalid([error])) =
    write_while_head_moves(
      context,
      base,
      fn() {
        let assert Ok(_) = write(context, hub, base, "one.eyg", "\"one\"")
        Nil
      },
      fn(reference) { "!int_add(" <> reference <> ", import \"./one.eyg\")" },
    )

  assert string.starts_with(error, "/main.eyg: ")
  let assert Ok([winner, original]) = storage.get_box_revisions(context, id)
  assert original == one
  let assert Ok(#(root, <<>>)) = v1.from_string(winner.root)
  assert Ok(Ok(<<"\"one\"">>))
    == storage.run(context, file_system.read(root, "/one.eyg"))
}

fn write(context, hub, ref, file, contents) {
  compute.edit_file(
    context,
    hub,
    ref,
    compute.write(_, [file], <<contents:utf8>>),
  )
}

// The local hub lets another request publish while the first is checking its
// candidate. Repeated lookups are safe because that edit is idempotent.
fn write_while_head_moves(context, ref, advance, code) {
  let port = process.new_subject()
  let number = ir.integer(1)
  let cid =
    ir_cid.from_tree(number, system.hash(effect.Sha256, _))(fn(cid) { cid })
  let id = v1.to_string(cid)
  let assert Ok(server) =
    mist.new(fn(request) {
      case request.path == "/modules/" <> id {
        True -> {
          advance()
          response.new(200)
          |> response.set_body(
            mist.Bytes(bytes_tree.from_bit_array(dag_json.to_block(number))),
          )
        }
        False ->
          response.new(404) |> response.set_body(mist.Bytes(bytes_tree.new()))
      }
    })
    |> mist.port(0)
    |> mist.after_start(fn(bound, _, _) { process.send(port, bound) })
    |> mist.start
  let assert Ok(port) = process.receive(port, 2000)
  let assert Ok(hub) =
    origin.from_string_strict("http://127.0.0.1:" <> int.to_string(port))
  let outcome = write(context, hub, ref, "main.eyg", code("#" <> id))
  process.unlink(server.pid)
  process.send_abnormal_exit(server.pid, atom.create("shutdown"))
  outcome
}

// TODO test that creating a box with an unknown cid is not possible
// TODO test that it needs a dir root
// TODO error for inserting the same name

pub fn start_a_terminal_with_pure_code_test() {
  let context = helpers.context()
  let assert Ok(box_id) = compute.create_named_box(context, "home")
  let assert Ok(compute.Pointer(id: terminal_id, sequence:)) =
    compute.attach_terminal(context, box_id)

  let terminals = helpers.terminals()

  let code = "let x = 2\n!int_add(x, 1)"
  let assert Ok(_seq) =
    compute.submit_code(terminals, context, terminal_id, sequence, code)
  // Sleep needed for async processing an access to the DB
  process.sleep(1000)

  assert history(context, terminal_id)
    == [
      terminals.Attached(box_id:),
      terminals.CodeSubmitted(base: 0, code:),
      terminals.CheckpointCommitted(
        root: file_system.empty_dir(),
        // Zero merged as the box has no history
        merged: 0,
        next: terminals.Concluded(Ok("3")),
      ),
    ]
}

fn history(context, terminal) {
  let assert Ok(history) = storage.terminal_history(context, terminal)
  list.map(history, pair.second)
}

pub fn secrets_are_per_organisation_test() {
  let context = helpers.context()
  let assert Ok(Nil) = compute.set_secret(context, "TOKEN", "abc")
  let assert Ok(Nil) = compute.set_secret(context, "A_KEY", "def")
  let assert Error(box.Invalid(_)) = compute.set_secret(context, "lower", "x")
  assert Ok(["A_KEY", "TOKEN"]) == compute.secret_names(context)
  assert Ok([]) == compute.secret_names(helpers.context())
  let assert Ok(Nil) = compute.delete_secret(context, "TOKEN")
  assert Ok(["A_KEY"]) == compute.secret_names(context)
}

// The database only holds sealed values, a secret sealed with another key is not read.
pub fn secrets_are_sealed_test() {
  let context = helpers.context()
  let assert Ok(Nil) = compute.set_secret(context, "TOKEN", "s3cr3t-value")
  let assert Ok(payloads) =
    "SELECT payload::text FROM organisation_events WHERE organisation = $1"
    |> pog.query
    |> pog.parameter(pog.text(context.organisation))
    |> pog.returning(decode.at([0], decode.string))
    |> pog.execute(context.conn)
  assert [] != payloads.rows
  assert !list.any(payloads.rows, string.contains(_, "s3cr3t"))
  assert Ok(dict.from_list([#("TOKEN", "s3cr3t-value")]))
    == compute.secrets(context)

  let other = storage.Context(..context, vault: vault.key("another key"))
  let assert Error(box.Failed(reason)) = compute.secrets(other)
  assert string.contains(reason, "TOKEN")
}
