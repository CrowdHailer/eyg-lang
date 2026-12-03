import gleam/list
import simplifile
import unixfs/mfs

// Run effects against blocks in memory.
pub fn run(effect, blocks) {
  case effect {
    mfs.Done(value) -> #(Ok(value), blocks)
    mfs.Get(cid, resume) ->
      case list.key_find(blocks, cid) {
        Ok(entry) -> run(resume(entry), blocks)
        Error(Nil) -> #(Error(simplifile.Enoent), blocks)
      }
    mfs.Put(entry, resume) -> {
      let stored = mfs.identify(entry)
      run(resume(stored), [#(stored.cid, entry), ..blocks])
    }
  }
}
