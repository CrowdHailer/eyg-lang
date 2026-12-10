import gleam/list
import lustre/attribute as a
import lustre/element
import lustre/element/html as h
import mysig/asset
import website/components
import website/routes/documentation/view
import website/routes/home/examples
import website/routes/home/state

fn example(state: state.State, id) {
  let state.State(mode:, cache:, ..) = state
  let buffer = state.get_example(state, id)
  view.render_example(
    buffer,
    id,
    mode,
    cache,
    state.UserClickedCode(id, _),
    state.PickerMessage,
    state.InputMessage,
  )
}

// fn hot_example(state: state.State, id) {
//   let buffer = state.get_example(state, id)
//   // let value = todo
//   // let ready_to_migrate = todo
//   h.div([], [
//     doc.render_example(
//       buffer,
//       state.mode,
//       id,
//       state.UserClickedCode(id, _),
//       state.PickerMessage,
//       state.InputMessage,
//     ),
//   ])
// }

fn page_area(content) {
  h.div(
    [
      a.styles([
        // #("min-height", "100vh")
      ]),
      a.class("vstack"),
    ],
    content,
  )
}

/// Route readers by intent instead of by file type: every audience gets a
/// different first page.
fn intent_cards() {
  let cards = [
    #("New to EYG", "Install it and write your first program.", "/guides/first-program"),
    #("Migrating", "Coming from Gleam? See what is different.", "/guides/eyg-for-gleam-users"),
    #("Embedding", "Run EYG inside your own application.", "/guides/embedding-eyg-in-gleam-programs"),
    #("Scripting", "Automate your computer with typed scripts.", "/guides/writing-scripts"),
  ]
  h.div([a.class("mx-auto w-full max-w-6xl px-4 py-12")], [
    h.h2([a.class("text-3xl font-bold mb-6")], [
      element.text("Where do you want to start?"),
    ]),
    h.div([a.class("grid gap-4 md:grid-cols-2 lg:grid-cols-4")],
      list.map(cards, fn(card) {
        let #(title, description, href) = card
        h.a(
          [
            a.href(href),
            a.class(
              "block border-2 border-black bg-white p-4 shadow-md hover:bg-green-100 h-full",
            ),
          ],
          [
            h.h3([a.class("text-xl font-bold")], [element.text(title)]),
            h.p([a.class("mt-2 text-gray-700")], [
              element.text(description),
            ]),
          ],
        )
      }),
    ),
  ])
}

fn feature(title, description, last, item, reverse) {
  h.div(
    [
      a.class("home-feature mx-auto w-full max-w-6xl gap-12"),
      a.classes([#("home-feature-reverse", reverse)]),
    ],
    [
      h.div([a.class("home-feature-item")], [
        h.h2([a.class("text-4xl my-8 font-bold")], [element.text(title)]),
        ..list.map(description, fn(d) {
          h.div([a.class("my-2 text-lg")], [element.text(d)])
        })
        |> list.append([last])
      ]),
      h.div([a.class("home-feature-item")], item),
    ],
  )
}

fn caption(text) {
  h.div([a.class("text-center font-bold text-gray-400")], [element.text(text)])
}

type Merit {
  Predictable
  Useful
  Confident
}

fn merit_colour(merit) {
  case merit {
    Predictable -> "green-100"
    Useful -> "pink-100"
    Confident -> "red-100"
  }
}

fn action(text, href, merit) {
  h.a(
    [
      a.href(href),
      a.class(
        "inline-block py-2 px-6 rounded-xl bg-"
        <> merit_colour(merit)
        <> " inline-block my-4 text-xl font-bold",
      ),
    ],
    [element.text(text)],
  )
}

pub fn view() {
  use penelopea <- asset.do(asset.load("src/website/images/pea.webp"))
  fn(s: state.State) {
    h.div([a.class("")], [
      components.header(),
      page_area([
        h.div([a.class("home-hero expand mx-auto w-full max-w-6xl")], [
          h.div([a.class("m-2")], [
            h.p([a.class("text-4xl font-bold")], [element.text("EYG")]),
            h.p([a.class("max-w-lg text-2xl")], [
              element.text(
                "A programming language for predictable, useful and confident development.",
              ),
            ]),
            // h.div([a.class("flex gap-2 mt-4 flex-wrap")], [
            //   h.a(
            //     [
            //       a.href("/editor"),
            //       a.class(
            //         "inline-block py-2 px-3 rounded-xl text-white font-bold bg-gray-900 border-2 border-gray-900",
            //       ),
            //     ],
            //     [element.text("Editor")],
            //   ),
            //   h.a(
            //     [
            //       a.href("/guides"),
            //       a.class(
            //         "border-2 border-black font-bold inline-block py-2 px-3 rounded-xl",
            //       ),
            //     ],
            //     [element.text("Guides")],
            //   ),
            // ]),
            h.div([a.class("mt-4 max-w-lg")], [
              h.p([a.class("text-sm text-gray-600 mb-1")], [
                element.text("Install in one line:"),
              ]),
              h.pre(
                [
                  a.class(
                    "bg-gray-900 text-green-100 text-sm rounded-lg p-3 overflow-x-auto",
                  ),
                ],
                [
                  h.code([], [
                    element.text("curl -fsSL https://eyg.run/install | bash"),
                  ]),
                ],
              ),
            ]),
          ]),
          h.p([a.class("")], [
            // element.text("EYG"),
            h.img([
              a.class("w-full max-w-xl"),
              a.src(asset.src(penelopea)),
              a.alt("Penelopea, EYG's mascot"),
              // a.styles([
            //   #("width", "500px"),
            //   #("height", "500px"),
            //   // #("vertical-align", "bottom"),
            // // #("margin-bottom", "-10px"),
            // // #("margin-top", "-10px"),
            // ]),
            ]),
          ]),
        ]),
      ]),
      intent_cards(),
      feature(
        "A powerful shell",
        [
          "Bring static typing and structural editing to the shell.",
          "Use the information from a sound type system in the shell.
          Every edit is check with helpful diagnostics so you need to remember less.",
          "The structural editor means you can never make a syntax error.
          Additionally every published package is one expression away from you.",
        ],
        action(
          "Stay up to date join the mailing list.",
          "#" <> components.signup,
          Useful,
        ),
        [
          h.div(
            [a.attribute("style", "padding:56.25% 0 0 0;position:relative;")],
            [
              h.iframe([
                a.src(
                  "https://player.vimeo.com/video/1241343282?badge=0&autopause=0&player_id=0&app_id=58479",
                ),
                a.attribute("frameborder", "0"),
                a.attribute(
                  "allow",
                  "autoplay; fullscreen; picture-in-picture; clipboard-write; encrypted-media; web-share",
                ),
                a.attribute("referrerpolicy", "strict-origin-when-cross-origin"),
                a.attribute(
                  "style",
                  "position:absolute;top:0;left:0;width:100%;height:100%;",
                ),
                a.attribute(
                  "title",
                  "30/10/2026, Statically typed structurally edited shell",
                ),
              ]),
            ],
          ),
        ],
        False,
      ),
      h.div([a.class("home-merits grid max-w-2xl gap-6 mx-auto")], [
        h.div(
          [
            a.class(
              "p-2 md:p-6 flex flex-col py-4 md:py-12 rounded-lg bg-green-100 neo-2xl",
            ),
          ],
          [
            h.div([a.class(" text-xl font-bold")], [
              element.text("Predictable:"),
            ]),
            h.p([], [
              element.text(
                " programs are deterministic, dependencies are immutable",
              ),
            ]),
          ],
        ),
        h.div(
          [
            a.class(
              "p-2 md:p-6 flex flex-col py-4 md:py-12 rounded-lg bg-pink-100 neo-2xl",
            ),
          ],
          [
            h.div([a.class(" text-xl font-bold")], [element.text("Useful:")]),
            h.p([], [
              element.text(
                " run anywhere, managed effects allow programs to declare runtime requirements",
              ),
            ]),
          ],
        ),
        h.div(
          [
            a.class(
              "p-2 md:p-6 flex flex-col py-4 md:py-12 rounded-lg bg-red-100 neo-2xl",
            ),
          ],
          [
            h.div([a.class(" text-xl font-bold")], [
              element.text("Confident:"),
            ]),
            h.p([], [
              element.text(
                " A sound structural type system guarantees programs never crash",
              ),
            ]),
          ],
        ),
      ]),
      // feature(
      //   "Edit with confidence",
      //   [
      //     "Edit your programs directly. Instead of carefully adjusting text the EYG editor allows you to confidently make structural changes to your program.",
      //     "Never miss a bracket or semi-colon again.",
      //   ],
      //   action("Watch the full guide", "#", Confident),
      //   [h.div([a.class("cover")], components.vimeo_intro())],
      //   True,
      // ),
      feature(
        "Run anywhere, safely.",
        [
          "EYG programs are sandboxed by default. All possible side effects are managed.",
          "Each runtime exposes it's own focused set of effects. The snippets on this page browser specific effects like Prompt and Download",
          "The effects of a program can be statically inferred before running it ensure your program can successfully run in the given context.",
        ],
        action(
          "Read more about the effects",
          "/documentation#perform-effect",
          Useful,
        ),
        [example(s, examples.browser_key)],
        False,
      ),
      feature(
        "Never crash",
        [
          "Guarantee that a program will never crash by checking it ahead of time.
        EYG can check that your program is sound without the need to add any type annotations.",
          "EYG's type system builds upon a proven mathematical foundation by using row typing.",
          // "Row types ensure consistency in your program's use of Records, Unions and Effects.",
        ],
        element.none(),
        [
          example(s, examples.type_check_key),
          caption("Click on error message to jump to error."),
        ],
        True,
      ),
      feature(
        "Business focused effects",
        [
          "An EYG effect can be any external implementation. This effect is at a higher abstraction than a HTTP fetch.",
          "The web environment can include an OAuth flow and the platform can manage tokens. This keeps your application totally unaware of security tokens",
        ],
        element.none(),
        [
          example(s, examples.dnsimple_key),
          caption("Click on error message to jump to error."),
        ],
        False,
      ),
      feature(
        // "Immutable references",
        // [
        //   "Every program, script or function has a unique reference.",
        //   "In EYG all packages and dependencies are fetched by reference, ensuring the same code is fetched everytime.",
        // ],
        "Robust ecosystem",
        [
          "Use an ecosystem of helpful packages to work faster. Share code with anyone using your unique handle.",
          "Signing up for account names is in closed beta for now. Get in touch to find out more",
        ],
        action(
          "Read the reference documentation.",
          "/documentation#references",
          Predictable,
        ),
        [example(s, examples.fetch_key)],
        True,
      ),
      feature(
        "Handle effects",
        [
          "Any effect can be intercepted using a handler. Provide a response to you effect without any side effects.",
          "Handling effects is great for testing; if all effects are handled then your program is deterministic. No more flakey tests.",
        ],
        action(
          "Read the effects documentation.",
          "/documentation#handle-effect",
          Confident,
        ),
        [
          example(s, examples.predictable_effects_key),
          caption("Click above to run and edit."),
        ],
        False,
      ),
      // feature(
      //   "Cross boundaries",
      //   [
      //     "Closure serialisation allows functions to be efficiently transformed back into source code and sent to other machines.",
      //     "Build client and server as a single strongly typed program. Even extend type guarantees over your build scripts.",
      //     "Other languages have the possiblity of closure serialisation, but EYG's runtime is designed to make them efficient.",
      //   ],
      //   action("Read the documentation.", "/documentation", Useful),
      //   [example(s, examples.closure_serialization_key)],
      //   False,
      // ),
      // feature(
      //   "Hot code reloading",
      //   [
      //     "Use EYG's structural type system to validate that updates will work ahead of time",
      //     "In this example you can increment the counter by clicking the rendered app.
      //   If you change the code the behaviour will update immediatly if safe.
      //   If the code changes modify the type then you will be asked for a migrate function.",
      //   ],
      //   action(
      //     "Stay up to date join the mailing list.",
      //     "#" <> components.signup,
      //     Confident,
      //   ),
      //   [hot_example(s, examples.hot_reload_key)],
      //   True,
      // ),
      feature(
        "An ecosystem of runtimes",
        [
          "EYG is built to support multiple runtimes. You have already seen this with closure serialisation",
          "In the future EYG will be available in many more places, e.g. arduino, CLI's and IPaaS.",
          "EYG makes this easy by having a carefully designed minimal AST.",
        ],
        action(
          "Stay up to date join the mailing list.",
          "#" <> components.signup,
          Confident,
        ),
        [],
        True,
      ),
      components.footer(),
    ])
  }
  |> asset.done()
}
