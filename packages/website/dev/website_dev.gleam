import argv
import filepath
import gleam/bit_array
import gleam/int
import gleam/io
import gleam/javascript/promise
import gleam/list
import gleam/result
import gleam/string
import lustre/element
import midas/continuation
import midas/defunctionalise as d
import midas/node
import mysig/build
import mysig/dev
import mysig/route.{Route}
import simplifile
import snag
import website/routes/documentation
import website/routes/editor
import website/routes/guides
import website/routes/home
import website/routes/llms
import website/routes/news
import website/routes/news/archive
import website/routes/news/edition
import website/routes/roadmap
import website/routes/workspace

pub fn main() {
  do_main(argv.load().arguments)
}

fn do_main(args) {
  use result <- promise.map(case args {
    [] as args | ["develop", ..args] -> develop(args)
    ["build"] -> build()
    ["email"] -> email()

    _ ->
      promise.resolve(snag.error("no runner for: " <> args |> string.join(" ")))
  })
  case result {
    Ok(Nil) -> Nil
    Error(reason) -> io.println(snag.pretty_print(reason))
  }
}

fn develop(_args) {
  dev.serve(routes())
  promise.resolve(Ok(Nil))
}

fn build() {
  use files <- promise.try_await(build.to_files(routes()))
  list.try_each(files, fn(file) {
    let #(path, bytes) = file

    use Nil <- result.try(
      simplifile.create_directory_all(filepath.directory_name("./dist" <> path)),
    )
    simplifile.write_bits("./dist" <> path, bytes)
  })
  |> snag.map_error(simplifile.describe_error)
  |> promise.resolve
}

fn routes() {
  let assert Ok(share) = simplifile.read_bits("src/website/share.png")
  let assert Ok(pea) = simplifile.read_bits("src/website/images/pea.webp")

  Route(index: route.Page(home.page()), items: [
    #("llms.txt", Route(route.Static(<<llms.content():utf8>>), [])),
    #("share.png", Route(route.Static(share), [])),
    // Keep for old emails
    #("pea.webp", Route(route.Static(pea), [])),
    #(
      "documentation",
      Route(index: route.Page(documentation.page()), items: []),
    ),
    // This old editor was a shell only
    #("shell", Route(index: route.Page(editor.page()), items: [])),
    #("editor", Route(index: route.Page(workspace.page()), items: [])),
    #("guides", guides.route()),
    #("news", news.route()),
    #("roadmap", Route(index: route.Page(roadmap.page()), items: [])),
  ])
}

const replace_string = "!CONTENT!"

fn email() {
  let assert [latest, ..] = archive.published
  let number = list.length(archive.published)
  let task =
    {
      use template <- continuation.try_then(d.read_file(
        "src/website/routes/news/edition/email.html",
      ))
      use template <- continuation.try(
        bit_array.to_string(template)
        |> result.replace_error("not a utf8 string"),
      )
      let content =
        edition.render(latest, number, "https://eyg.run/pea.webp")
        |> element.to_string
        |> string.replace("src=\"/", "src=\"https://eyg.run/")
      let output = string.replace(template, replace_string, content)
      d.write_file("email.html", <<output:utf8>>)
    }(fn(result) { d.Done(result.map_error(result, snag.new)) })

  use written <- promise.map(node.run(task, "."))
  use Nil <- result.map(written)
  io.println(
    "Subject: EYG News #" <> int.to_string(number) <> " — " <> latest.title,
  )
}
