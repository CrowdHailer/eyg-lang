import gleam/dynamic/decode
import pog

pub fn insert(organisation: String, sealed: String) -> pog.Query(String) {
  "INSERT INTO secrets (organisation, sealed) VALUES ($1, $2) RETURNING id::TEXT"
  |> pog.query
  |> pog.parameter(pog.text(organisation))
  |> pog.parameter(pog.text(sealed))
  |> pog.returning(decode.field(0, decode.string, decode.success))
}

pub fn clear(organisation: String, name: String) -> pog.Query(String) {
  "UPDATE secrets SET sealed = NULL
  FROM secrets_view AS latest
  WHERE latest.organisation = $1 AND latest.name = $2
    AND secrets.organisation = latest.organisation AND secrets.id = latest.id
    AND secrets.sealed IS NOT NULL
  RETURNING secrets.id::TEXT"
  |> pog.query
  |> pog.parameter(pog.text(organisation))
  |> pog.parameter(pog.text(name))
  |> pog.returning(decode.field(0, decode.string, decode.success))
}

pub fn list(organisation: String) -> pog.Query(#(String, String)) {
  "SELECT name, sealed FROM secrets_view
  WHERE organisation = $1 AND sealed IS NOT NULL
  ORDER BY name"
  |> pog.query
  |> pog.parameter(pog.text(organisation))
  |> pog.returning({
    use name <- decode.field(0, decode.string)
    use sealed <- decode.field(1, decode.string)
    decode.success(#(name, sealed))
  })
}
