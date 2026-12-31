import cloud/beam/box_session
import envoy
import touch_grass/screen

pub fn standalone_display_test() {
  case envoy.get("EYG_SCREEN_CAPTURE"), envoy.get("EYG_SCREEN_INPUT") {
    Ok("1"), Ok("1") -> {
      let session = box_session.start_box("test", "display")
      let assert Ok(screen.Frame(1280, 720, <<137, 80, 78, 71, _:bytes>>)) =
        box_session.screen(session, screen.Capture)
      assert box_session.screen(session, screen.Move(21, 32))
        == Ok(screen.empty)
      let other = box_session.start_box("test", "display")
      let assert Error(_) = box_session.screen(other, screen.Capture)
      box_session.close(other)
      box_session.close(session)
      let assert Error(_) = box_session.screen(session, screen.Capture)
      Nil
    }
    _, _ -> Nil
  }
}
