# overlay_web

The state, view model, and tool implementation for the overlay agent.
`overlay_public` runs this state machine in the browser.

## Development

```sh
gleam test
```

To run the public page against a local hub:

```sh
cd ../overlay_public
EYG_HUB=http://localhost:8001 bun run dev
```

Open [localhost:5173/overlay/](http://localhost:5173/overlay/).
`EYG_HUB` selects the hub proxied by the development server for module and package lookups.
It defaults to `https://eyg.run`.
