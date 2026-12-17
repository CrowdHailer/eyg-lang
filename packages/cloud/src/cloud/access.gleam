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
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import pog

pub type Client {
  User(user_id: String)
}

pub type Permission {
  Root(organisation: String, role: members.Role)
  WithPolicy(organisation: String, box_id: String, policy: String)
}

/// Whether a client with the permission can use the box's policy with the name, such as to start a chat with it.
/// A client with a policy can only use its own.
pub fn can_use_policy(permission: Permission, box_id: String, name: String) {
  case permission {
    Root(..) -> True
    WithPolicy(box_id: b, policy:, ..) -> b == box_id && policy == name
  }
}

/// Start the organisation with its owner, it fails if the organisation has members.
pub fn create_organisation(
  conn: pog.Connection,
  organisation: String,
  owner: String,
) -> Result(Nil, pog.QueryError) {
  data.set_member_role(conn, organisation, owner, members.Owner, None)
  |> result.replace(Nil)
}

pub fn add_member(context: storage.Context, user_id) {
  use previous <- result.try(data.organisation_sequence(
    context.conn,
    context.organisation,
  ))

  data.set_member_role(
    context.conn,
    context.organisation,
    user_id,
    members.Member,
    previous,
  )
  |> result.replace(Nil)
}

pub fn remove_member(context: storage.Context, user_id) {
  use previous <- result.try(data.organisation_sequence(
    context.conn,
    context.organisation,
  ))

  data.remove_member(context.conn, context.organisation, user_id, previous)
  |> result.replace(Nil)
}

/// The user's current organisations and roles, ordered by organisation.
/// Users are outside organisations so this query spans all organisations.
pub fn roles(
  conn: pog.Connection,
  client: Client,
) -> Result(List(Permission), pog.QueryError) {
  case client {
    User(user_id:) -> {
      use memberships <- result.map(user_roles(conn, user_id))
      list.map(memberships, fn(membership) {
        let #(org, role) = membership
        Root(org, role)
      })
    }
    //
  }
}

pub fn user_roles(conn, user_id) {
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
