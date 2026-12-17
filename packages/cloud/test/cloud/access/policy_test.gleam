import cloud/access/policy
import cloud/compute
import cloud/compute/box
import cloud/helpers

pub fn load_a_policy_from_a_box_test() {
  let context = helpers.context()
  let assert Ok(home) = compute.create_named_box(context, "home")
  assert Error(box.Invalid(["The policy open is missing"]))
    == policy.load_policy(context, home.id, "open")
    |> drop
  helpers.write_file(
    context,
    home.id,
    "/_box/policies/open",
    helpers.open_policy,
  )
  let assert Ok(_) = policy.load_policy(context, home.id, "open")
  // A policy has a field for every effect that is gated.
  helpers.write_file(context, home.id, "/_box/policies/empty", "{}")
  let assert Error(box.Invalid([_])) =
    policy.load_policy(context, home.id, "empty")
  helpers.write_file(context, home.id, "/_box/policies/broken", "{")
  let assert Error(box.Invalid([_])) =
    policy.load_policy(context, home.id, "broken")
  assert Error(box.Missing)
    == policy.load_policy(context, "missing", "open") |> drop
}

fn drop(result) {
  case result {
    Ok(_) -> Ok(Nil)
    Error(reason) -> Error(reason)
  }
}
