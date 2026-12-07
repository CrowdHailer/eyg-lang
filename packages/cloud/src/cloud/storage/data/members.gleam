import gleam/dynamic/decode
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

/// Return the current role for a member in an organisation.
/// Absent or removed members have no row.
pub fn role(organisation: String, user_id: String) -> pog.Query(Role) {
  "SELECT role FROM members_view
  WHERE organisation = $1 AND user_id = $2"
  |> pog.query
  |> pog.parameter(pog.text(organisation))
  |> pog.parameter(pog.text(user_id))
  |> pog.returning(decode.field(0, role_decoder(), decode.success))
}

/// The user's current organisations and roles, ordered by organisation.
pub fn roles(user_id: String) -> pog.Query(#(String, Role)) {
  "SELECT organisation, role FROM members_view
  WHERE user_id = $1
  ORDER BY organisation"
  |> pog.query
  |> pog.parameter(pog.text(user_id))
  |> pog.returning({
    use organisation <- decode.field(0, decode.string)
    use role <- decode.field(1, role_decoder())
    decode.success(#(organisation, role))
  })
}

fn role_decoder() -> decode.Decoder(Role) {
  use role <- decode.then(decode.string)
  case role {
    "member" -> decode.success(Member)
    "owner" -> decode.success(Owner)
    _ -> decode.failure(Member, "role")
  }
}
