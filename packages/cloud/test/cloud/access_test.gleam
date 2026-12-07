import cloud/access
import cloud/helpers
import pog

pub fn an_organisation_starts_with_its_owner_test() {
  let context = helpers.context()
  let owner = helpers.user(context)
  assert access.is_member(context, owner) == Ok(False)

  assert access.create_organisation(context, owner) == Ok(Nil)
  assert access.is_member(context, owner) == Ok(True)
  assert access.is_owner(context, owner) == Ok(True)

  let other = helpers.user(context)
  assert access.is_member(context, other) == Ok(False)

  // An organisation is started once.
  let assert Error(reason) = access.create_organisation(context, other)
  let assert pog.ConstraintViolated(..) = reason
}
