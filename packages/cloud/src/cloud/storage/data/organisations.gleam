//// Organisations is the bounded domain that handles tenant isolation.
//// Event based audit history audit history grouped by an organisation.
//// 
//// Events in an organisation are attached to the organisation or an entity within the organisation.
//// All entities have globally unique entity id's this allows a terminal, artifact or box to have a unique URL.
//// All event named are in the past tense
//// 
//// This module includes both the `ArchiveEvent` with is the base layer of event sourcing and the business `Event`.
//// Maybe these are worth separating
//// 
//// Each data domain does not define its own event label.
//// That structure is global over the code base and is defined in the data.gleam file.
//// 
//// Each entity has a view in the database that gives the latest values for that entity.
//// This logic as well as other entity specific queries would ideally belong in domain directories,
//// i.e. box views in the compute bounded context.
//// However SQL does not offer the ability to compose queries and all views are applied as migrations.
//// For that reason the data layer knows the details of the entities stored in it.

import cloud/storage/data/members
import cloud/storage/data/providers
import gleam/dynamic
import gleam/dynamic/decode
import gleam/json
import gleam/option.{type Option}
import pog

pub fn current_sequence(organisation_id: String) -> pog.Query(Int) {
  "SELECT seq
FROM organisations_view
WHERE organisation = $1"
  |> pog.query
  |> pog.parameter(pog.text(organisation_id))
  |> pog.returning(decode.field(0, decode.int, decode.success))
}

/// What is a better name for this?
/// It's an event sourced entry/record.
/// Ledger or journal
pub type ArchiveEvent(t) {
  OrganisationEvent(kind: String, payload: t)
  EntityEvent(kind: String, payload: t, entity_type: String, entity_id: String)
}

fn entity_type(event) {
  case event {
    OrganisationEvent(..) -> "organisation"
    EntityEvent(entity_type:, ..) -> entity_type
  }
}

fn entity_id(event, organisation) {
  case event {
    OrganisationEvent(..) -> organisation
    EntityEvent(entity_id:, ..) -> entity_id
  }
}

pub fn insert_event(
  event: ArchiveEvent(json.Json),
  previous_seq,
  organisation,
) {
  "INSERT INTO organisation_events (organisation, entity_type, entity_id, kind, previous_seq, payload)
  VALUES ($1, $2, $3, $4, $5, $6::jsonb)
  RETURNING organisation, entity_type, entity_id, kind, seq, previous_seq, payload::TEXT, (EXTRACT(EPOCH FROM recorded_at) * 1000000)::BIGINT"
  |> pog.query()
  |> pog.parameter(pog.text(organisation))
  |> pog.parameter(pog.text(entity_type(event)))
  |> pog.parameter(pog.text(entity_id(event, organisation)))
  |> pog.parameter(pog.text(event.kind))
  |> pog.parameter(pog.nullable(pog.int, previous_seq))
  |> pog.parameter(pog.text(json.to_string(event.payload)))
  |> pog.returning(row_decoder())
}

pub type Row {
  Row(
    organisation: String,
    entity: String,
    entity_id: String,
    kind: String,
    seq: Int,
    previous: Option(Int),
    payload: dynamic.Dynamic,
  )
}

fn row_decoder() -> decode.Decoder(Row) {
  use organisation <- decode.field(0, decode.string)
  use entity <- decode.field(1, decode.string)
  use entity_id <- decode.field(2, decode.string)
  use kind <- decode.field(3, decode.string)
  use seq <- decode.field(4, decode.int)
  use previous <- decode.field(5, decode.optional(decode.int))
  use payload <- decode.field(6, decode.dynamic)
  decode.success(Row(
    organisation:,
    entity:,
    entity_id:,
    kind:,
    seq:,
    previous:,
    payload:,
  ))
}

pub type Event {
  MemberRoleSet(user_id: String, role: members.Role)
  MemberRemoved(user_id: String)
  BoxRenamed(box_id: String, name: String)
  /// The ID of the sealed value in the secrets table.
  SecretSet(name: String, id: String)
  SecretDeleted(name: String, id: String)
  /// An llm provider of the organisation, chats name the provider they use.
  ProviderSet(providers.Provider)
  ProviderDeleted(name: String)
}

pub fn event_kind(event: Event) {
  case event {
    MemberRoleSet(..) -> "member_role_set"
    MemberRemoved(..) -> "member_removed"
    BoxRenamed(..) -> "box_renamed"
    SecretSet(..) -> "secret_set"
    SecretDeleted(..) -> "secret_deleted"
    ProviderSet(..) -> "provider_set"
    ProviderDeleted(..) -> "provider_deleted"
  }
}

pub fn event_to_json(event: Event) {
  case event {
    MemberRoleSet(user_id:, role:) -> member_role_set_to_json(user_id, role)
    MemberRemoved(user_id:) -> member_removed_to_json(user_id)
    BoxRenamed(box_id:, name:) -> box_renamed_to_json(box_id, name)
    SecretSet(name:, id:) | SecretDeleted(name:, id:) ->
      json.object([
        #("name", json.string(name)),
        #("id", json.string(id)),
      ])
    ProviderDeleted(name:) -> json.object([#("name", json.string(name))])
    ProviderSet(provider) -> providers.provider_to_json(provider)
  }
}

fn member_role_set_to_json(user_id, role) {
  json.object([
    #("user_id", json.string(user_id)),
    #("role", json.string(members.role_to_string(role))),
  ])
}

fn member_removed_to_json(user_id) {
  json.object([#("user_id", json.string(user_id))])
}

fn box_renamed_to_json(box_id, name) {
  json.object([#("box", json.string(box_id)), #("name", json.string(name))])
}
