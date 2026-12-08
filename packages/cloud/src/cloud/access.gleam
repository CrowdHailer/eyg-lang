//// Access manages user access to compute resources
//// 
//// Membership, roles and permissions are all managed within an organisation boundary.
//// The access domain boundary does not include identity or authentication
//// 
//// A member is only identified by user_id in the access context.
//// The only roles a member may have are member or owner.
//// 
//// Note: The commited choice for this domain is to build authorization, not rely on a service (i.e. clerk) or framework (e.g. howdy)
//// This is to remaining sufficient control to integrate with signing in the hub.
//// Authenticating with SSH is novel and something we intend to do.

import cloud/storage
import cloud/storage/data
import cloud/storage/data/members
import gleam/option.{None, Some}
import gleam/result
import pog

/// Start the organisation with its owner, it fails if the organisation has members.
pub fn create_organisation(
  conn: pog.Connection,
  organisation: String,
  owner: String,
) -> Result(Nil, pog.QueryError) {
  data.MemberRoleSet(user_id: owner, role: members.Owner)
  |> data.append_event(conn, organisation, _, None)
  |> result.replace(Nil)
}

pub fn add_member(context: storage.Context, user_id) {
  use previous <- result.try(data.organisation_sequence(
    context.conn,
    context.organisation,
  ))

  data.MemberRoleSet(user_id:, role: members.Member)
  |> data.append_event(context.conn, context.organisation, _, previous)
  |> result.replace(Nil)
}

pub fn remove_member(context: storage.Context, user_id) {
  use previous <- result.try(data.organisation_sequence(
    context.conn,
    context.organisation,
  ))

  data.MemberRemoved(user_id:)
  |> data.append_event(context.conn, context.organisation, _, previous)
  |> result.replace(Nil)
}

/// The user's current organisations and roles, ordered by organisation.
/// Users are outside organisations so this query spans all organisations.
pub fn roles(
  conn: pog.Connection,
  user_id: String,
) -> Result(List(#(String, members.Role)), pog.QueryError) {
  data.member_roles(conn, user_id)
}

/// Owners also have member access.
pub fn is_member(
  context: storage.Context,
  user_id: String,
) -> Result(Bool, pog.QueryError) {
  data.member_role(context.conn, context.organisation, user_id)
  |> result.map(option.is_some)
}

pub fn is_owner(
  context: storage.Context,
  user_id: String,
) -> Result(Bool, pog.QueryError) {
  data.member_role(context.conn, context.organisation, user_id)
  |> result.map(fn(role) { role == Some(members.Owner) })
}
