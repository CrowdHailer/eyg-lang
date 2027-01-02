import os from "node:os";

/// A server that redirects `/redirect` and otherwise responds with the host header.
export function serve(check) {
  const server = Bun.serve({
    port: 0,
    hostname: "127.0.0.1",
    fetch(request) {
      return new URL(request.url).pathname == "/redirect"
        ? Response.redirect("/", 302)
        : new Response(request.headers.get("host"));
    },
  });
  return check(server.port).finally(() => server.stop(true));
}

export function ownAddress() {
  const addresses = Object.values(os.networkInterfaces()).flat();
  return (addresses.find(({ internal }) => !internal) ?? addresses[0]).address;
}
