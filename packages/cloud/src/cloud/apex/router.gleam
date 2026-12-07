import howdy/controller

pub fn route(_context) {
  controller.new("/")
  |> controller.get("/", fn(ctx) { controller.text(ctx, "hello") })
  |> controller.build
}
