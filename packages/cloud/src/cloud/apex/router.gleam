import cloud/apex/boxes
import cloud/apex/identity
import howdy/controller

pub fn route(context) {
  controller.new("/")
  |> controller.get("/", fn(ctx) { controller.text(ctx, "hello") })
  |> controller.post("/sign_up", fn(ctx) { identity.sign_up(ctx, context) })
  |> controller.post("/sign_in", fn(ctx) { identity.sign_in(ctx, context) })
  |> controller.get("/me", fn(ctx) { identity.me(ctx.request, context) })
  |> controller.get("/boxes", fn(ctx) { boxes.list(ctx.request, context) })
  |> controller.build
}
