import cloud/apex/api/server
import cloud/apex/artifacts
import cloud/apex/boxes
import cloud/apex/chats
import cloud/apex/identity
import cloud/apex/secrets
import cloud/apex/terminals
import cloud/compute
import gleam/bool
import gleam/int
import gleam/list
import gleam/string
import howdy/controller

pub fn route(context) {
  controller.new("/")
  |> controller.get("/", fn(ctx) { controller.text(ctx, "hello") })
  |> controller.post("/sign_up", fn(ctx) { identity.sign_up(ctx, context) })
  |> controller.post("/sign_in", fn(ctx) { identity.sign_in(ctx, context) })
  |> controller.post("/sign_out", fn(ctx) {
    identity.sign_out(ctx.request, context)
  })
  |> controller.get("/me", fn(ctx) { identity.me(ctx.request, context) })
  // rails pluralises CRUD paths
  |> controller.get("/boxes", fn(ctx) { boxes.list(ctx.request, context) })
  |> controller.post("/boxes", fn(ctx) { boxes.create(ctx.request, context) })
  // Getting a box does not include revisions, they might be many many of them,
  // For now list is the only way to get boxes
  // |> controller.get("/boxes/:id", fn(ctx) { boxes.get(ctx.request, context) })
  |> controller.get("/boxes/:id/revisions", fn(ctx) {
    let assert Ok(box_id) = controller.param(ctx, "id")
    boxes.revisions(ctx.request, box_id, context)
  })
  |> controller.post("/boxes/:id/revisions/:seq/files/*path", fn(ctx) {
    use ref, path <- fs_params(ctx)
    boxes.write_file(ctx.request, ref, path, context)
  })
  |> controller.post("/boxes/:id/revisions/:seq/delete/*path", fn(ctx) {
    use ref, path <- fs_params(ctx)
    boxes.delete(ctx.request, ref, path, context)
  })
  |> controller.get("/roots/:cid/entries/*path", fn(ctx) {
    let assert Ok(cid) = controller.param(ctx, "cid")
    let assert Ok(path) = controller.param(ctx, "path")
    let path = case path {
      "" -> []
      _ -> string.split(path, "/")
    }
    boxes.get_entry(ctx.request, cid, path, context)
  })
  |> controller.get("/secrets", fn(ctx) { secrets.list(ctx.request, context) })
  |> controller.put("/secrets/:name", fn(ctx) {
    let assert Ok(name) = controller.param(ctx, "name")
    secrets.set(ctx.request, name, context)
  })
  |> controller.delete("/secrets/:name", fn(ctx) {
    let assert Ok(name) = controller.param(ctx, "name")
    secrets.delete(ctx.request, name, context)
  })
  |> controller.get("/boxes/:id/terminals", fn(ctx) {
    let assert Ok(box) = controller.param(ctx, "id")
    terminals.list(ctx.request, box, context)
  })
  |> controller.post("/boxes/:id/terminals", fn(ctx) {
    let assert Ok(box) = controller.param(ctx, "id")
    terminals.attach(ctx.request, box, context)
  })
  |> controller.get("/terminals/:id", fn(ctx) {
    let assert Ok(id) = controller.param(ctx, "id")
    terminals.get(ctx.request, id, context)
  })
  |> controller.post("/terminals/:id/submissions", fn(ctx) {
    let assert Ok(id) = controller.param(ctx, "id")
    terminals.submit(ctx.request, id, context)
  })
  |> controller.get("/terminals/:id/events", fn(ctx) {
    let assert Ok(id) = controller.param(ctx, "id")
    terminals.events(ctx, id, context)
  })
  |> controller.get("/terminals/:id/trace", fn(ctx) {
    let assert Ok(id) = controller.param(ctx, "id")
    terminals.trace(ctx.request, id, context)
  })
  |> controller.post("/terminals/:id/halt", fn(ctx) {
    let assert Ok(id) = controller.param(ctx, "id")
    terminals.halt(ctx.request, id, context)
  })
  |> controller.post("/terminals/:id/clear", fn(ctx) {
    let assert Ok(id) = controller.param(ctx, "id")
    terminals.clear(ctx.request, id, context)
  })
  |> controller.get("/llms", fn(ctx) { chats.llms(ctx.request, context) })
  |> controller.get("/boxes/:id/chats", fn(ctx) {
    let assert Ok(box) = controller.param(ctx, "id")
    chats.list(ctx.request, box, context)
  })
  |> controller.post("/boxes/:id/chats", fn(ctx) {
    let assert Ok(box) = controller.param(ctx, "id")
    chats.start(ctx.request, box, context)
  })
  |> controller.get("/chats/:id", fn(ctx) {
    let assert Ok(id) = controller.param(ctx, "id")
    chats.get(ctx.request, id, context)
  })
  |> controller.post("/chats/:id/messages", fn(ctx) {
    let assert Ok(id) = controller.param(ctx, "id")
    chats.send(ctx.request, id, context)
  })
  |> controller.post("/chats/:id/cancel", fn(ctx) {
    let assert Ok(id) = controller.param(ctx, "id")
    chats.cancel(ctx.request, id, context)
  })
  |> controller.get("/chats/:id/trace", fn(ctx) {
    let assert Ok(id) = controller.param(ctx, "id")
    chats.trace(ctx.request, id, context)
  })
  |> controller.get("/chats/:id/arriving", fn(ctx) {
    let assert Ok(id) = controller.param(ctx, "id")
    chats.arriving(ctx.request, id, context)
  })
  |> controller.get("/artifacts/:box/:root/*path", fn(ctx) {
    let assert Ok(box) = controller.param(ctx, "box")
    let assert Ok(root) = controller.param(ctx, "root")
    let assert Ok(path) = controller.param(ctx, "path")
    artifacts.read(box, root, path, context)
  })
  |> controller.build
}

fn fs_params(ctx, then) {
  let assert Ok(box_id) = controller.param(ctx, "id")
  let assert Ok(seq) = controller.param(ctx, "seq")
  let assert Ok(path) = controller.param(ctx, "path")
  let path = string.split(path, "/")
  use <- bool.guard(
    list.any(path, fn(part) { part == "" || part == "." || part == ".." }),
    server.reason(400, "Expected a file path"),
  )
  case int.parse(seq) {
    Ok(n) if n >= 0 -> then(compute.Pointer(box_id, n), path)
    _ -> server.reason(400, "seq must be a number")
  }
}
