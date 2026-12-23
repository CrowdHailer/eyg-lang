import { Result$Ok, Result$Error } from "../../gleam.mjs";
export const create = () => new globalThis.AbortController();
export const abort = controller => controller.abort();
export function request(controller, request) {
  try {
    return Result$Ok(new globalThis.Request(request, {
      signal: controller.signal, redirect: "error"
    }));
  } catch (error) { return Result$Error(String(error)); }
}
