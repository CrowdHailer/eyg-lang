import cloud/compute
import cloud/compute/box
import cloud/helpers
import cloud/storage
import cloud/storage/data
import cloud/storage/data/terminals
import cloud/system
import eyg/ir/cid as ir_cid
import eyg/ir/dag_json
import eyg/ir/tree as ir
import gleam/bytes_tree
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
import reki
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

pub fn create_box_after_attaching_a_terminal_test() {
  let context = helpers.context()
  let assert Ok(data.Box(id:, ..)) = compute.create_named_box(context, "first")
  let assert Ok(_) = compute.attach_terminal(context, id)
  let assert Ok(_) = compute.create_named_box(context, "second")
}

pub fn read_box_filesystem_test() {
  let context = helpers.context()
  let hub = origin.https("eyg.test")
  let assert Ok(path) = mfs.path("hello.txt")
  let assert Ok(Ok(root)) =
    storage.run(context, mfs.write(mfs.Directory([]), path, <<"world">>))
  let assert Ok(mfs.Stored(cid: root, ..)) = storage.run(context, mfs.put(root))

  let assert Ok(row) = compute.create_unnamed_box(context, hub, root)

  let assert Ok(Some(box)) = storage.get_box(context, row.entity_id)
  let assert Some(key) = box.root

  assert key == root
  assert storage.run(context, {
      use dir <- mfs.then(mfs.get(key))
      mfs.read(dir, path)
    })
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
  let assert Ok(path) = mfs.path("main.eyg")
  let assert Ok(Ok(root)) =
    storage.run(
      context,
      mfs.write(mfs.Directory([]), path, <<"import \"./missing.eyg\"">>),
    )
  let assert Ok(mfs.Stored(cid: root, ..)) = storage.run(context, mfs.put(root))
  let assert Error(box.Invalid([_, ..])) =
    compute.create_unnamed_box(context, origin.https("eyg.test"), root)
  assert compute.list_boxes(context) == Ok([])
}

pub fn retry_merges_concurrent_valid_edits_test() {
  let context = helpers.context()
  let assert Ok(data.Box(id:, ..)) = compute.create_named_box(context, "home")
  let base = compute.Pointer(id, None)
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

  let root = merged.root
  let assert Ok(Ok(entries)) =
    storage.run(context, {
      use dir <- mfs.then(mfs.get(root))
      mfs.read_directory(dir, [])
    })
  let names = list.map(entries, fn(link) { mfs.segment_to_string(link.name) })
  assert ["main.eyg", "other.eyg"] == list.sort(names, string.compare)
  let assert Ok([latest, _]) = storage.get_box_revisions(context, id)
  assert merged == latest
}

pub fn retry_rechecks_the_new_merge_test() {
  let context = helpers.context()
  let hub = origin.https("eyg.test")
  let assert Ok(data.Box(id:, ..)) = compute.create_named_box(context, "home")
  let assert Ok(one) =
    write(context, hub, compute.Pointer(id, None), "one.eyg", "1")
  let base = compute.Pointer(id, Some(one.seq))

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
  let root = winner.root
  let assert Ok(path) = mfs.path("one.eyg")
  assert Ok(Ok(<<"\"one\"">>))
    == storage.run(context, {
      use dir <- mfs.then(mfs.get(root))
      mfs.read(dir, path)
    })
}

fn write(context, hub, ref, file, contents) {
  let assert Ok(path) = mfs.path(file)
  compute.edit_file(
    context,
    hub,
    ref,
    compute.write(_, path, <<contents:utf8>>),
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
  let hub = helpers.hub()
  let assert Ok(data.Box(id:, ..)) = compute.create_named_box(context, "home")
  let assert Ok(compute.Pointer(id: terminal_id, sequence: Some(sequence))) =
    compute.attach_terminal(context, id)

  let registry = reki.new()
  let assert Ok(_) = reki.start(registry)

  let code = "let x = 2\n!int_add(x, 1)"
  let assert Ok(_seq) =
    compute.submit_code(registry, context, hub, terminal_id, sequence, code)
  // Sleep needed for async processing an access to the DB
  process.sleep(1000)

  assert history(context, terminal_id)
    == [
      terminals.Attached(box_id: id),
      terminals.CodeSubmitted(base: None, code:),
      terminals.CheckpointCommitted(
        root: None,
        // None merged as the box has no history
        merged: None,
        next: terminals.Concluded(Ok("3")),
      ),
    ]
}

fn history(context, terminal) {
  let assert Ok(history) = storage.terminal_history(context, terminal)
  list.map(history, pair.second)
}
