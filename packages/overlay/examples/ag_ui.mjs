// Local demonstration only. Run after gleam build --target javascript.
import { respond } from "../build/dev/javascript/overlay/ag_ui_demo.mjs";
import { new$ as fresh } from "../build/dev/javascript/overlay/overlay/chat.mjs";

const threads = new Map();
const server = Bun.serve({
  hostname: "127.0.0.1",
  port: Number(process.env.PORT ?? 3030),
  async fetch(request) {
    if (request.method !== "POST") return new Response(null, { status: 405 });
    const body = await request.text();
    let thread;
    try { thread = JSON.parse(body).threadId; } catch {}
    if (!thread || typeof thread !== "string")
      return new Response("Expected threadId", { status: 400 });
    const stream = new ReadableStream({
      start(out) {
        const emit = data => out.enqueue(new TextEncoder().encode(`data: ${data}\n\n`));
        const result = respond(threads.get(thread) ?? fresh(), body);
        if (result.isOk()) {
          const [chat, events] = result[0];
          threads.set(thread, chat);
          for (const event of events) emit(event);
        } else emit(JSON.stringify({ type: "RUN_ERROR", message: result[0] }));
        out.close();
      },
    });
    return new Response(stream, { headers: { "Content-Type": "text/event-stream" } });
  },
});
console.log(`AG-UI listening on ${server.url}`);
