# Overlay LLM

A unified API for LLM chat completion across providers.

Supported providers include
- [Mistral](https://mistral.ai/)
- [Ollama](https://ollama.com/)
- OpenAI-compatible Chat Completions servers

Build model discovery requests with `provider.models_request` and decode them with
`provider.models_response`. For chat, use `provider.completion_request` or
`provider.stream_completion_request`. Both take the LLM, system prompt, message
history and tools for the current request.

Pass each streaming response chunk to `stream.push`. Show interim text from
`stream.completion` and check `stream.finish` at EOF before executing tools.
The final stream includes provider-reported token counts. The host supplies
the transport, credentials and cancellation.

## Development

```sh
gleam run   # Run the project
gleam test  # Run the tests
```

## Credit

Created for [EYG](https://eyg.run/), a new integration focused programming language.
