import cloud/apex/access
import howdy/controller

pub fn route(context) {
  controller.new("/")
  |> controller.get("/", fn(ctx) { controller.text(ctx, "hello") })
  |> controller.post("/sign_up", fn(ctx) { access.sign_up(ctx, context) })
  |> controller.build
}
