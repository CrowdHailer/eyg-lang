import gleam/bit_array
import gleam/dict
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import jot
import lustre/attribute as a
import lustre/element
import lustre/element/html as h
import mysig/asset
import mysig/html
import mysig/route as route_builder
import pamphlet
import pamphlet/djot
import pamphlet/lustre
import shellout
import simplifile
import website/components
import website/guide_highlight
import website/routes/common
import website/routes/home

pub type Guide {
  Guide(
    slug: String,
    name: String,
    description: String,
    group: String,
    order: Int,
    // Derived from git history at build time (see git_last_modified);
    // never from frontmatter.
    updated: Option(String),
    document: jot.Document,
  )
}

// Guides without an explicit order read last, after the curated path.
const unlisted_order = 1000

// The freshness note on a guide page is derived from git history (the last
// commit touching the file), never a hand-written frontmatter date: a stale
// manual stamp erodes trust in the project, not just the page. When git
// history is unavailable or untrustworthy (no repo, shallow clone, missing
// git) the page renders no date rather than a wrong one.
fn git_last_modified(path) -> Option(String) {
  let shallow =
    shellout.command(
      run: "git",
      with: ["rev-parse", "--is-shallow-repository"],
      in: ".",
      opt: [],
    )
  case shallow {
    Ok(text) ->
      case string.trim(text) {
        "true" -> None
        _ ->
          case shellout.command(
            run: "git",
            with: ["log", "-1", "--format=%cs", "--", path],
            in: ".",
            opt: [],
          ) {
            Ok(text) ->
              case is_date(string.trim(text)) {
                True -> Some(string.trim(text))
                False -> None
              }
            Error(_) -> None
          }
      }
    Error(_) -> None
  }
}

// A committer date in `%cs` form: exactly YYYY-MM-DD.
fn is_date(text) -> Bool {
  let chars = string.to_graphemes(text)
  case chars {
    [y1, y2, y3, y4, "-", m1, m2, "-", d1, d2] ->
      list.all([y1, y2, y3, y4, m1, m2, d1, d2], fn(c) {
        case c {
          "0" | "1" | "2" | "3" | "4" | "5" | "6" | "7" | "8" | "9" -> True
          _ -> False
        }
      })
    _ -> False
  }
}

fn to_int(text) {
  case int.parse(text) {
    Ok(value) -> value
    Error(Nil) -> unlisted_order
  }
}

fn all(root) -> List(Guide) {
  let assert Ok(paths) = simplifile.get_files(root)
  list.filter_map(paths, fn(path) {
    let assert Ok(raw) = simplifile.read(path)
    let #(front, document) = pamphlet.parse(raw)

    use name <- result.try(list.key_find(front, "name"))
    use description <- result.try(list.key_find(front, "description"))
    let slug =
      list.key_find(front, "slug")
      |> result.unwrap(
        name
        |> string.replace(" ", "-")
        |> string.replace("_", "-")
        |> string.lowercase
        |> string.trim,
      )
    let group = list.key_find(front, "group") |> result.unwrap("Guides")
    let order =
      list.key_find(front, "order")
      |> result.unwrap("")
      |> to_int
    Ok(Guide(
      slug:,
      name:,
      description:,
      group:,
      order:,
      updated: git_last_modified(path),
      document:,
    ))
  })
  |> list.sort(fn(a, b) { int.compare(a.order, b.order) })
}

pub fn from_repo() {
  all("../../guides")
}

/// Guides grouped for the index, in order of their `order:` frontmatter.
/// Group headings appear in a fixed order; within a group guides are sorted.
fn grouped() {
  let groups = [
    "Start here",
    "Language",
    "Effects",
    "Tooling",
    "Embedding",
    "Integrations",
  ]
  let by_group = from_repo() |> list.group(fn(guide) { guide.group })
  list.flat_map(groups, fn(group) {
    case dict.get(by_group, group) {
      Ok(guides) ->
        case guides {
          [] -> []
          _ -> [group_section(#(group, guides))]
        }
      Error(Nil) -> []
    }
  })
  |> list.flatten
}

pub fn route() {
  route_builder.Route(
    index: route_builder.Page(index_page()),
    items: list.flat_map(from_repo(), fn(guide) {
      let Guide(slug:, document:, ..) = guide
      let md_content =
        djot.to_markup(document, djot.default())(bit_array.from_string)
      [
        #(
          slug,
          route_builder.Route(
            index: route_builder.Page(guide_page(guide)),
            items: [],
          ),
        ),
        #(
          slug <> ".md",
          route_builder.Route(
            index: route_builder.Static(md_content),
            items: [],
          ),
        ),
      ]
    }),
  )
}

fn layout(path, title, description, body) {
  use layout <- asset.do(asset.load(home.layout_path))
  use neo <- asset.do(asset.load("src/website/routes/neo.css"))
  use pamphlet_style <- asset.do(asset.load("src/website/routes/pamphlet.css"))
  html.doc(
    list.flatten([
      [
        html.stylesheet(html.tailwind_2_2_11),
        html.stylesheet(asset.src(layout)),
        html.stylesheet(asset.src(neo)),
        html.stylesheet(asset.src(pamphlet_style)),
      ],
      common.page_meta(path, title, description),
      common.diagnostics(),
    ]),
    body,
  )
  |> asset.done()
}

fn index_body() {
  [
    components.header(),
    h.main([a.class("mx-auto w-full max-w-5xl px-4 pt-20 pb-16")], [
      h.h1([a.class("text-4xl font-bold leading-tight")], [
        element.text("Guides"),
      ]),
      h.p([a.class("mt-3 max-w-2xl text-lg leading-7 text-gray-700")], [
        element.text(
          "Static references for installing EYG, writing programs, using effects, and embedding the runtime.",
        ),
      ]),
      ..grouped()
    ]),
    components.footer(),
  ]
}

fn group_section(pair) {
  let #(group, guides) = pair
  [
    h.h2([a.class("mt-10 text-2xl font-bold")], [element.text(group)]),
    h.div([a.class("mt-4 grid gap-4 md:grid-cols-2")], list.map(guides, card)),
  ]
}

fn card(guide) {
  let Guide(slug:, name:, description:, ..) = guide
  h.a(
    [
      a.href("/guides/" <> slug),
      a.class(
        "block border-2 border-black bg-white p-4 shadow-md hover:bg-green-100",
      ),
    ],
    [
      h.h2([a.class("text-xl font-bold")], [element.text(name)]),
      h.p([a.class("mt-2 leading-6 text-gray-700")], [element.text(description)]),
    ],
  )
}

pub fn index_page() {
  use content <- asset.do(layout(
    "/guides",
    "EYG guides",
    "Guides for installing, writing and embedding EYG.",
    index_body(),
  ))
  asset.done(element.to_document_string(content))
}

fn guide_body(guide) {
  let Guide(document:, updated:, ..) = guide
  let content =
    lustre.to_lustre(document, guide_highlight.renderer())(fn(x) { x })
  let updated_note = case updated {
    Some(date) ->
      h.p([a.class("mt-2 text-sm text-gray-500")], [
        element.text("Last updated " <> date),
      ])
    None -> element.none()
  }
  [
    components.header(),
    h.main([a.class("mx-auto w-full max-w-4xl px-4 pt-20 pb-16")], [
      h.a([a.href("/guides"), a.class("font-bold underline")], [
        element.text("Guides"),
      ]),
      updated_note,
      h.article([a.class("pamphlet mt-4")], [content]),
    ]),
    components.footer(),
  ]
}

pub fn guide_page(guide: Guide) {
  let Guide(slug:, name:, description:, ..) = guide
  use content <- asset.do(layout(
    "/guides/" <> slug,
    name,
    description,
    guide_body(guide),
  ))
  asset.done(element.to_document_string(content))
}
