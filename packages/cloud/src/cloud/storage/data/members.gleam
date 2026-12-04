import gleam/dynamic/decode
import gleam/option.{type Option, None, Some}
import pog

pub type Role {
  Member
  Owner
}

pub fn role_to_string(role: Role) {
  case role {
    Member -> "member"
    Owner -> "owner"
  }
}

/// Return the latest role for a member in an organisation.
/// If the member has been removed then the role is `None`.
pub fn role(organisation: String, user_id: String) -> pog.Query(Option(Role)) {
  "SELECT CASE WHEN kind = 'member_role_set' THEN payload->>'role' END
  FROM organisation_events
  WHERE organisation = $1 AND entity_type = 'self' AND entity_id = $1
    AND kind IN ('member_role_set', 'member_removed')
    AND payload->>'user_id' = $2
  ORDER BY seq DESC
  LIMIT 1"
  |> pog.query
  |> pog.parameter(pog.text(organisation))
  |> pog.parameter(pog.text(user_id))
  |> pog.returning({
    use role <- decode.field(0, decode.optional(decode.string))
    case role {
      Some("member") -> decode.success(Some(Member))
      Some("owner") -> decode.success(Some(Owner))
      _ -> decode.failure(None, "role")
    }
  })
}
