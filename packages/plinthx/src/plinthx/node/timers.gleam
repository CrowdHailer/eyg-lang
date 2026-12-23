//// https://nodejs.org/api/timers.html

pub type Timer

@external(javascript, "node:timers", "setTimeout")
pub fn set_timeout(callback: fn() -> Nil, milliseconds: Int) -> Timer

@external(javascript, "node:timers", "clearTimeout")
pub fn clear_timeout(timer: Timer) -> Nil
