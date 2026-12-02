//// Access manages user access to compute resources
//// 
//// Membership, roles and permissions are all managed within an organisation boundary.
//// The access domain boundary does not include identity or authentication
//// 
//// A member is only identified by user_id in the access context.
//// The only roles a member may have are member or owner.

import cloud/storage
import cloud/storage/data
import cloud/storage/data/members
import gleam/option.{None, Some}
import gleam/result
import pog

/// Start the organisation with its owner, it fails if the organisation has members.
pub fn create_organisation(
  context: storage.Context,
  owner: String,
) -> Result(Nil, pog.QueryError) {
  data.MemberRoleSet(user_id: owner, role: members.Owner)
  |> data.append_event(context.conn, context.organisation, _, None)
  |> result.replace(Nil)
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
