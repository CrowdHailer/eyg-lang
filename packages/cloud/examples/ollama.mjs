// Local deterministic HTTP fixture for agent_demo. No model credentials.
const server = Bun.serve({
  hostname: "127.0.0.1",
  port: 31918,
  async fetch(req) {
    const { stream, messages } = await req.json();
    if (!stream) return new Response(null, { status: 400 });
    const last = messages.at(-1).content;
    const tool = messages.find(m => m.role === "tool");
    const parts = tool
      ? [{ content: last === "Say goodbye." ? "Goodbye." : "Answer: " + tool.content }]
      : [
          { content: "I will " },
          { content: "calculate it." },
          { content: "", tool_calls: [
            { function: { name: "run", arguments: { code: "!int_add(19, 23)" } } },
          ] },
        ];
    // An async generator sends each line before sleeping.
    const body = async function* () {
      for (const message of parts) {
        const done = message === parts.at(-1);
        yield new TextEncoder().encode(JSON.stringify({ message, done }) + "\n");
        await Bun.sleep(400);
      }
    };
    return new Response(body(), { headers: { "content-type": "application/x-ndjson" } });
  },
});
console.log("Local Ollama fixture", server.url.href);
