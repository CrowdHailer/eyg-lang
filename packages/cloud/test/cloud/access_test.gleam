import cloud/access
import cloud/helpers
import cloud/identity
import cloud/storage/data/members
import pog

pub fn an_organisation_starts_with_its_owner_test() {
  let context = helpers.context()
  let identity.Session(owner, _) = helpers.user(context.conn)
  assert Ok(False) == access.is_member(context, owner)
  assert Ok(Nil)
    == access.create_organisation(context.conn, context.organisation, owner)
  assert Ok(True) == access.is_member(context, owner)
  assert Ok(True) == access.is_owner(context, owner)
  let identity.Session(other, _) = helpers.user(context.conn)
  assert Ok(False) == access.is_member(context, other)
  // An organisation is started once.
  let assert Error(reason) =
    access.create_organisation(context.conn, context.organisation, other)
  let assert pog.ConstraintViolated(..) = reason
}

pub fn user_has_no_role_when_removed_test() {
  let context = helpers.context()
  let identity.Session(owner, _) = helpers.user(context.conn)
  assert Ok(Nil)
    == access.create_organisation(context.conn, context.organisation, owner)

  let identity.Session(member, _) = helpers.user(context.conn)
  assert Ok(Nil) == access.add_member(context, member)
  assert Ok(True) == access.is_member(context, member)
  assert Ok([#(context.organisation, members.Member)])
    == access.user_roles(context.conn, member)

  assert Ok(Nil) == access.remove_member(context, member)
  assert Ok(False) == access.is_member(context, member)
  assert Ok([]) == access.user_roles(context.conn, member)
}
