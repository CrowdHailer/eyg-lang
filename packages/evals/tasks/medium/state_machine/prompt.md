A door is `Closed`, `Open` or `Locked` and starts `Closed`. `open` works when it is Closed, `close` works when it is Open, `lock` works when it is Closed and `unlock` works when it is Locked and makes it Closed. Any other event is ignored.
Apply the events: open, lock, close, lock, open, unlock, open, close, open.
Return a record `{state, ignored}` with the final state as a tagged value such as `Open({})` and the number of ignored events.
