import cloud/apex/boxes
import cloud/apex/identity
import howdy/controller

pub fn route(context) {
  controller.new("/")
  |> controller.get("/", fn(ctx) { controller.text(ctx, "hello") })
  |> controller.post("/sign_up", fn(ctx) { identity.sign_up(ctx, context) })
  |> controller.post("/sign_in", fn(ctx) { identity.sign_in(ctx, context) })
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
  // // post with content type bit-array if uploading a car file
  // |> controller.post("/boxes/:id/revisions/:seq/file/*path", fn(ctx) {
  //   boxes.write_file(ctx.request, context)
  // })
  // |> controller.post("/boxes/:id/revisions/:seq/delete/*path", fn(ctx) {
  //   boxes.delete(ctx.request, context)
  // })
  |> controller.build
}
