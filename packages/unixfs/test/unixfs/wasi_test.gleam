import unixfs/changes
import unixfs/mfs
import unixfs/wasi

pub fn check_mount_test() {
  let assert Ok(root) = mfs.path("/box/work")
  assert wasi.decode(<<"Cd">>, root)
    == Ok(wasi.Check(changes.ReadDirectory("/box/work")))
  assert wasi.decode(<<"Cr", 0:16, 17:48, "src/file">>, root)
    == Ok(wasi.Check(changes.ReadFile("/box/work/src/file", 17)))
  let assert Error(_) = wasi.decode(<<"Cd../private">>, root)
  let assert Error(_) = wasi.decode(<<"Cd/absolute">>, root)
}

pub fn mutations_are_relative_to_the_mount_test() {
  let assert Ok(root) = mfs.path("/project")
  assert wasi.decode(<<"Cw", 5:16, "a/bin", 0, 255>>, root)
    == Ok(wasi.Check(changes.WriteFile("/project/a/bin", <<0, 255>>)))
  assert wasi.decode(<<"Cm", "build">>, root)
    == Ok(wasi.Check(changes.MakeDirectory("/project/build")))
  assert wasi.decode(<<"Cx", "old">>, root)
    == Ok(wasi.Check(changes.DeleteFile("/project/old")))
  let assert Error(_) = wasi.decode(<<"Cw", 4:16, "../x">>, root)
  let assert Error(_) = wasi.decode(<<"Cw", 2:16, "x">>, root)
  let assert Error(_) = wasi.decode(<<"Cx">>, root)
  let assert Error(_) = wasi.decode(<<"Cm/abs">>, root)
}

pub fn outcome_test() {
  assert wasi.decode(<<"Rexit 5">>, []) == Ok(wasi.Exit(5))
  assert wasi.decode(<<"Rout-of-fuel">>, []) == Ok(wasi.Stopped("out of fuel"))
  let assert Error(_) = wasi.decode(<<"Rexit invalid">>, [])
  let assert Error(_) = wasi.decode(<<"D">>, [])
}
