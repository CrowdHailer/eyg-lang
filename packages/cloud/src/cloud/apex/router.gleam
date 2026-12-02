//// The API comes first, a client only uses the API.
//// Signing up and in, the client and artifacts are public.
//// Every other request is to an organisation, `/organisations/:id/...`, by a member of it with a token, see `apex/access`.

import cloud/apex/access as access_api
import cloud/apex/api
import cloud/apex/artifacts
import cloud/apex/boxes
import cloud/apex/chats
import cloud/apex/client
import cloud/apex/terminals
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
    [], http.Get -> client.page()
    ["client", ..path], http.Get -> client.asset(path)
    ["artifacts", box, root, ..path], http.Get ->
      artifacts.read(box, root, string.join(path, "/"), system)
    ["access", "sign_up"], http.Post -> access_api.sign_up(ctx, system)
    ["access", "sign_in"], http.Post -> access_api.sign_in(ctx, system)
    ["access", "sign_out"], http.Post -> access_api.sign_out(ctx, system)
    ["access", "me"], http.Get -> access_api.me(ctx, system)
    ["organisations", organisation, ..segments], method -> {
      use storage <- access_api.member(ctx, system, organisation)
      // Everything a member reads or writes is in the organisation.
      let context = service.compute(system, organisation)
      let assistance = service.assistance(system, organisation)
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
        ["boxes", id, "terminals"], http.Get -> terminals.list(id, storage)
        ["boxes", id, "terminals"], http.Post -> terminals.create(id, storage)
        ["boxes", id, "chats"], http.Get -> chats.list(id, assistance)
        ["boxes", id, "chats"], http.Post -> chats.create(ctx, id, assistance)
        ["boxes", id, "calls"], http.Post -> chats.calls(ctx, id, assistance)
        ["secrets"], http.Get -> boxes.secrets(storage)
        ["secrets", name], http.Put -> boxes.set_secret(ctx, name, storage)
        ["secrets", name], http.Delete -> boxes.delete_secret(name, storage)
        ["terminals"], http.Get -> terminals.recent(ctx, storage)
        ["terminals"], http.Post -> terminals.start(storage)
        ["terminals", id], http.Get -> terminals.get(id, storage)
        ["terminals", id, "submissions"], http.Post ->
          terminals.submit(ctx, id, context)
        ["terminals", id, "halt"], http.Post -> terminals.halt(id, context)
        ["terminals", id, "clear"], http.Post -> terminals.clear(id, context)
        ["terminals", id, "fork"], http.Post -> terminals.fork(id, storage)
        ["terminals", id, "events"], http.Get -> terminals.export(id, storage)
        ["terminals", id, "stream"], http.Get ->
          terminals.subscribe(ctx, id, storage)
        ["terminals", id, "trace"], http.Get -> terminals.trace(id, storage)
        ["llms"], http.Get -> chats.llms(assistance)
        ["chats"], http.Get -> chats.recent(ctx, assistance)
        ["chats", id], http.Get -> chats.get(id, assistance)
        ["chats", id, "messages"], http.Post -> chats.send(ctx, id, assistance)
        ["chats", id, "cancel"], http.Post -> chats.cancel(id, assistance)
        ["chats", id, "arriving"], http.Get -> chats.arriving(id, assistance)
        ["chats", id, "events"], http.Get -> chats.export(id, assistance)
        ["chats", id, "trace"], http.Get -> chats.trace(id, assistance)
        _, _ -> api.status(404)
      }
    }
    _, _ -> api.status(404)
  }
}
