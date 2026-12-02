//// The API comes first, a client only uses the API.
//// Signing up and in, the client and artifacts are public.
//// Every other request is to an organisation, `/organisations/:id/...`, by a member of it with a token, see `apex/access`.

import cloud/apex/access as access_api
import cloud/apex/api
import cloud/apex/boxes
import cloud/service.{type System}
import gleam/http
import gleam/http/request
import gleam/http/response.{type Response}
import gleam/list
import gleam/string
import howdy/content.{type Content}
import howdy/controller

/// howdy routes requests by patterns written as strings.
/// Every request is given to `route` instead, which matches on its path and method.
pub fn controller(system: System) -> controller.Controller {
  [http.Get, http.Post, http.Put, http.Patch, http.Delete]
  |> list.fold(controller.new("/"), fn(controller, method) {
    controller.route(controller, method, "/*path", route(_, system))
  })
  |> controller.build
}

pub fn route(ctx: controller.Context, system: System) -> Response(Content) {
  case request.path_segments(ctx.request), ctx.request.method {
    ["access", "sign_up"], http.Post -> access_api.sign_up(ctx, system)
    ["access", "sign_in"], http.Post -> access_api.sign_in(ctx, system)
    ["access", "sign_out"], http.Post -> access_api.sign_out(ctx, system)
    ["access", "me"], http.Get -> access_api.me(ctx, system)
    ["organisations", organisation, ..segments], method -> {
      use storage <- access_api.member(ctx, system, organisation)
      // Everything a member reads or writes is in the organisation.
      let context = service.compute(system, organisation)
      case segments, method {
        ["boxes"], http.Get -> boxes.list(storage)
        ["boxes"], http.Post -> boxes.create(ctx, storage)
        ["boxes", id], http.Get -> boxes.get(id, storage)
        ["boxes", id, "files", ..path], method -> {
          let path = "/" <> string.join(path, "/")
          case method {
            http.Get -> boxes.read(ctx, id, path, storage)
            http.Put -> boxes.write(ctx, id, path, context)
            http.Delete -> boxes.delete(ctx, id, path, context)
            _ ->
              api.status(405)
              |> response.set_header("allow", "GET, PUT, DELETE")
          }
        }
        ["secrets"], http.Get -> boxes.secrets(storage)
        ["secrets", name], http.Put -> boxes.set_secret(ctx, name, storage)
        ["secrets", name], http.Delete -> boxes.delete_secret(name, storage)
        _, _ -> api.status(404)
      }
    }
    _, _ -> api.status(404)
  }
}
