import argv
import eyg/evals/attempt
import eyg/evals/prompt
import eyg/evals/recording
import eyg/evals/report
import eyg/evals/task
import eyg/evals/workspace
import eyg/sdk
import eyg/sdk/agent
import filepath
import gleam/dict
import gleam/int
import gleam/io
import gleam/javascript/promise.{type Promise}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import javascript/mutable_reference as reference
import loam/system
import overlay/llm/provider
import overlay/llm/provider/ollama

const help =
  "Measure how well models write EYG.

  run     give tasks to models and grade the programs
  check   run the reference solution of every task
  report  compare results, give the files written by run

Options for run
  --model NAMES       separated by commas
  --task NAMES        tasks or tiers separated by commas, default is every task
  --prompt PATHS      files separated by commas, default is the agent's prompt `shipped`
  --how one-shot|agentic|repair
  --samples N         attempts for each task
  --concurrency N     attempts at the same time
  --out PATH          where to add results, default runs/latest.jsonl
  --replay            only use recorded completions

Set OLLAMA_API_KEY to use models from ollama.com.
"

type Options {
  Options(
    models: List(String),
    tasks: List(String),
    prompts: List(String),
    how: String,
    samples: Int,
    concurrency: Int,
    out: String,
    replay: Bool,
  )
}

pub fn main() -> Promise(Nil) {
  use result <- promise.await(case argv.load().arguments {
    ["run", ..rest] -> {
      use options <- promise.try_await(promise.resolve(options(rest)))
      run(options)
    }
    ["check", ..tasks] -> check(tasks)
    ["report", ..files] -> system.run(compare(files))
    _ -> promise.resolve(Ok(help))
  })
  case result {
    Ok(text) -> system.stdout(text <> "\n")
    Error(reason) -> {
      use Nil <- system.then(system.write_stderr(reason <> "\n"))
      system.exit(1)
    }
  }
  |> system.run
}

fn options(arguments) {
  use pairs <- result.try(pairs(arguments, []))
  let text = fn(key, default) { dict.get(pairs, key) |> result.unwrap(default) }
  let names = fn(key, default) {
    string.split(text(key, default), ",")
    |> list.filter(fn(name) { name != "" })
  }
  use samples <- result.try(number(text("samples", "1")))
  use concurrency <- result.try(number(text("concurrency", "4")))
  Ok(Options(
    models: names("model", "gpt-oss:20b"),
    tasks: names("task", ""),
    prompts: names("prompt", prompt.shipped),
    how: text("how", "one-shot"),
    samples:,
    concurrency:,
    out: text("out", "runs/latest.jsonl"),
    replay: dict.has_key(pairs, "replay"),
  ))
}

fn pairs(arguments, acc) {
  case arguments {
    [] -> Ok(dict.from_list(acc))
    ["--replay", ..rest] -> pairs(rest, [#("replay", ""), ..acc])
    ["--" <> key, value, ..rest] -> pairs(rest, [#(key, value), ..acc])
    [other, ..] -> Error("unexpected argument " <> other)
  }
}

fn number(text) {
  int.parse(text) |> result.replace_error("not a number " <> text)
}

/// The packages a program can use, attempts have no network to load others.
const packages = ["standard", "json", "http", "aok", "dnsimple"]

fn tasks(
  selection: List(String),
) -> system.Effect(Result(List(workspace.Ready), String)) {
  use names <- system.then(task.names("tasks", selection))
  use names <- system.try(names)
  use cwd <- system.then(system.cwd())
  use cwd <- system.try(cwd)
  use session <- system.then(sdk.prepare(sdk.new(cwd), packages))
  use session <- system.try(session)
  system.traverse(names, fn(name) {
    use task <- system.then(task.load("tasks", name))
    use task <- system.try(task)
    workspace.prepare(session, task)
  })
  |> system.map(result.all)
}

type Job {
  Job(
    model: String,
    prompt: #(String, String),
    ready: workspace.Ready,
    /// The name and code of a program to repair.
    mistake: Option(#(String, String)),
    sample: Int,
  )
}

fn run(options: Options) -> Promise(Result(String, String)) {
  let Options(how:, out:, replay:, ..) = options
  use ready <- promise.try_await(system.run(tasks(options.tasks)))
  use key <- promise.await(system.run(system.env("OLLAMA_API_KEY")))
  use prompts <- promise.try_await(
    system.traverse(options.prompts, fn(name) {
      use text <- system.map(prompt.load(name))
      result.map(text, fn(text) {
        #(filepath.base_name(name) |> filepath.strip_extension, text)
      })
    })
    |> system.map(result.all)
    |> system.run,
  )
  let config = case key {
    Some(key) -> ollama.cloud(key)
    None -> ollama.local()
  }
  let jobs = {
    use sample <- list.flat_map(int.range(
      from: options.samples,
      to: 0,
      with: [],
      run: list.prepend,
    ))
    use ready <- list.flat_map(ready)
    use mistake <- list.flat_map(case how {
      "repair" -> list.map(ready.task.mistakes, Some)
      _ -> [None]
    })
    use prompt <- list.flat_map(prompts)
    use model <- list.map(options.models)
    Job(model:, prompt:, ready:, mistake:, sample:)
  }
  let asked = reference.new(0)
  let refused = reference.new(None)
  use rows <- promise.await(
    lanes(jobs, options.concurrency, fn(job) {
      let live = fn(request) {
        case reference.get(refused) {
          Some(response) -> system.Done(response)
          None -> {
            reference.update(asked, int.add(_, 1))
            use response <- system.map(recording.retry(system.fetch, 30)(
              request,
            ))
            let _ = case result.map(response, recording.used_up) {
              Ok(True) -> reference.set(refused, Some(response))
              _ -> None
            }
            response
          }
        }
      }
      use row <- promise.map(system.run(work(job, config, how, replay, live)))
      io.println_error(string.join(
        [row.verdict, row.task, row.model, row.prompt, first_line(row.detail)],
        "  ",
      ))
      row
    }),
  )
  // A second run of the same prompt is not new evidence, so say how much of it was.
  io.println_error(
    int.to_string(reference.get(asked))
    <> " requests to the provider for "
    <> int.to_string(list.length(rows))
    <> " attempts, all other completions are recordings",
  )
  let text = list.map(rows, report.encode) |> string.join("\n")
  use _ <- promise.await(
    system.run(system.create_directory(filepath.directory_name(out))),
  )
  use written <- promise.map(
    system.run(system.append_file_bits(out, <<text:utf8, "\n">>)),
  )
  let text = report.table(rows) <> "\n\n" <> report.comparison(rows)
  result.replace(written, string.trim_end(text))
  |> result.replace_error("could not write " <> out)
}

fn work(job: Job, config, how, replay, live) {
  let Job(model:, prompt: #(name, system_prompt), ready:, mistake:, sample:) =
    job
  let llm = provider.Llm(provider.Ollama(config), model)
  let config = agent.Config(llm:, system_prompt:, max_completions: 25)
  let directory = recording.directory("recordings", model)
  let complete = case replay {
    True -> recording.replay(directory, sample)
    False -> recording.or_record(directory, sample, llm.provider, live)
  }
  let #(task, attempt) = case mistake, how {
    Some(#(mistake, code)), _ -> {
      let written = recording.program(code)
      let task =
        filepath.join(ready.task.name, filepath.strip_extension(mistake))
      #(task, attempt.repair(config, ready, written, complete))
    }
    None, "agentic" -> #(
      ready.task.name,
      attempt.agentic(config, ready, complete),
    )
    None, _ -> #(ready.task.name, attempt.one_shot(config, ready, complete))
  }
  use attempt <- system.map(attempt)
  report.row(model, name, how, task, sample, attempt)
}

fn first_line(text) {
  string.split(text, "\n")
  |> list.first
  |> result.unwrap("")
  |> string.slice(0, 120)
}

/// Work through a shared queue with a number of jobs at the same time.
fn lanes(jobs: List(a), count: Int, work: fn(a) -> Promise(b)) {
  let queue = reference.new(jobs)
  let done = reference.new([])
  list.repeat(Nil, int.max(count, 1))
  |> list.map(fn(_) { lane(queue, done, work) })
  |> promise.await_list
  |> promise.map(fn(_) { reference.get(done) |> list.reverse })
}

fn lane(queue, done, work) -> Promise(Nil) {
  case reference.get(queue) {
    [] -> promise.resolve(Nil)
    [job, ..rest] -> {
      reference.set(queue, rest)
      use result <- promise.await(work(job))
      reference.update(done, list.prepend(_, result))
      lane(queue, done, work)
    }
  }
}

fn check(selection) {
  use ready <- promise.try_await(system.run(tasks(selection)))
  use problems <- promise.map(
    system.run(
      system.traverse(ready, fn(ready) {
        let path = filepath.join(ready.task.directory, "solution.eyg")
        use code <- system.map(system.read_file(path))
        case code {
          Error(_) -> Error(ready.task.name <> ": no solution.eyg")
          Ok(code) -> attempt.check(ready, code)
        }
      }),
    ),
  )
  case result.partition(problems) {
    #(passed, []) -> Ok(int.to_string(list.length(passed)) <> " solutions pass")
    #(_, problems) -> Error(string.join(list.reverse(problems), "\n"))
  }
}

fn compare(files) {
  use texts <- system.map(system.traverse(files, system.read_file))
  use texts <- result.try(result.all(texts))
  use rows <- result.map(
    list.try_map(texts, report.read)
    |> result.replace_error("a file is not a list of results"),
  )
  let rows = list.flatten(rows)
  [
    report.table(rows),
    report.comparison(rows),
    report.waste(rows),
    report.failures(rows),
  ]
  |> list.filter(fn(part) { part != "" })
  |> string.join("\n\n")
}
