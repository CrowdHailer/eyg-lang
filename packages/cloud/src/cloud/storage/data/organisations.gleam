import gleam/dynamic/decode
import pog

pub fn current_sequence(organisation_id: String) -> pog.Query(Int) {
  "SELECT seq
FROM organisations_view
WHERE organisation = $1"
  |> pog.query
  |> pog.parameter(pog.text(organisation_id))
  |> pog.returning(decode.field(0, decode.int, decode.success))
}
