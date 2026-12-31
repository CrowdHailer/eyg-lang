import eyg/interpreter/value as v
import gleam/bit_array
import touch_grass/screen

pub fn commands_test() {
  assert screen.decode(v.Tagged("Capture", v.unit())) == Ok(screen.Capture)
  let assert Error(_) = screen.decode(v.Tagged("Display", v.String(":99")))
  assert screen.request(screen.Click(12, 34)) == Ok("click 12 34")
  assert screen.request(screen.Move(0, 0)) == Ok("move 0 0")
  assert screen.request(screen.Type("a b")) == Ok("type a b")
  let assert Error(_) = screen.request(screen.Type("text\ncapture"))
  let assert Error(_) = screen.request(screen.Press("Tab\rcapture"))
  let assert Error(_) = screen.request(screen.Click(-1, 1))
  let assert Error(_) = screen.request(screen.Press("Control+o"))
  assert screen.request(screen.Press("Enter")) == Ok("press Enter")
}

pub fn only_capture_returns_pixels_test() {
  let bytes = <<137, 80, 78, 71, 13, 10, 26, 10, 13:32, "IHDR", 3:32, 2:32>>
  let line = "png 3 2 " <> bit_array.base64_encode(bytes, True)
  assert screen.reply(screen.Capture, line) == Ok(screen.Frame(3, 2, bytes))
  let assert Error(_) = screen.reply(screen.Press("Enter"), line)
  let assert Error(_) = screen.reply(screen.Capture, "ok")
  let assert Error(_) =
    screen.reply(
      screen.Capture,
      "png 3 4 " <> bit_array.base64_encode(bytes, True),
    )
  assert screen.reply(screen.Click(3, 4), "ok") == Ok(screen.empty)
}
