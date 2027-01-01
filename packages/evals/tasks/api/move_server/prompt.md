The server with the address 203.0.113.10 has moved to 198.51.100.7.
Use the DNSimple API to change every A record with the old address, in all of the zones of the account, so that it has the new address and a TTL of 300. Do not change any other record.

Return the number of A records that have the new address afterwards.

Authenticate every request with the access token `dnsimple_a_evaltoken`. This is an account access token.

Endpoints that return a list are paginated. The query parameter `page` selects the page, starting from 1, and `per_page` sets its size, 30 by default and 100 at most.

This is the relevant part of the OpenAPI document of the API:

```yaml
openapi: 3.1.1
servers:
  - url: "https://api.dnsimple.com/v2"
    description: DNSimple Production API
    variables: {}
security:
  - bearerAuth: []
paths:
  /whoami:
    get:
      description: Retrieves the details about the current authenticated entity used to access the API.
      parameters: []
      operationId: whoami
      tags: ["identity"]
      responses:
        200:
          description: "Either user or account may be nil, depending on how you are authenticated."
          content:
            application/json:
              schema:
                type: object
                required: ["data"]
                properties:
                  data:
                    oneOf:
                      - type: object
                        required: ["account", "user"]
                        properties:
                          account:
                            $ref: "#/components/schemas/Account"
                          user:
                            type: ["object", "null"]
                      - type: object
                        required: ["account", "user"]
                        properties:
                          user:
                            $ref: "#/components/schemas/User"
                          account:
                            type: ["object", "null"]
      summary: Whoami
  /{account}/zones:
    get:
      description: Lists the zones in the account.
      parameters:
        - $ref: "#/components/parameters/Account"
        - name: name_like
          in: query
          required: false
          description: Only include zones containing given string
          schema:
            type: string
        - $ref: "#/components/parameters/SortZones"
      operationId: listZones
      tags: ["zones"]
      responses:
        200:
          description: Successfully retrieved account zone list.
          content:
            application/json:
              schema:
                type: object
                required: ["data", "pagination"]
                properties:
                  data:
                    type: array
                    items:
                      $ref: "#/components/schemas/Zone"
                  pagination:
                    $ref: "#/components/schemas/Pagination"
      summary: List zones
  /{account}/zones/{zone}/records:
    get:
      description: Lists the records for a zone.
      parameters:
        - $ref: "#/components/parameters/Account"
        - $ref: "#/components/parameters/Zone"
        - name: name_like
          in: query
          required: false
          description: Only include records containing given string
          schema:
            type: string
        - name: name
          in: query
          required: false
          description: Only include records with name equal to given string
          schema:
            type: string
        - name: type
          in: query
          required: false
          description: Only include records with record type equal to given string
          schema:
            type: string
        - $ref: "#/components/parameters/SortZoneRecords"
      operationId: listZoneRecords
      tags: ["zones"]
      responses:
        200:
          description: Successfully retrieved zone records list.
          content:
            application/json:
              schema:
                type: object
                required: ["data", "pagination"]
                properties:
                  data:
                    type: array
                    items:
                      $ref: "#/components/schemas/ZoneRecord"
                  pagination:
                    $ref: "#/components/schemas/Pagination"
      summary: List zone records
  /{account}/zones/{zone}/records/{zonerecord}:
    patch:
      description: "Updates the zone record details.\n\nThe following fields are updateable. You can pass zero or any of them."
      parameters:
        - $ref: "#/components/parameters/Account"
        - $ref: "#/components/parameters/Zone"
        - $ref: "#/components/parameters/ZoneRecord"
      operationId: updateZoneRecord
      tags: ["zones"]
      requestBody:
        $ref: "#/components/requestBodies/ZoneRecordUpdate"
      responses:
        200:
          description: Successfully updated zone record.
          content:
            application/json:
              schema:
                type: object
                required: ["data"]
                properties:
                  data:
                    $ref: "#/components/schemas/ZoneRecord"
      summary: Update a zone record
components:
  securitySchemes:
    bearerAuth:
      type: http
      scheme: bearer
  schemas:
    Account:
      type: object
      required: ["id", "email", "plan_identifier", "created_at", "updated_at"]
      properties:
        id:
          type: integer
        email:
          type: string
        plan_identifier:
          type: string
        created_at:
          $ref: "#/components/schemas/DateTimeCreatedAt"
        updated_at:
          $ref: "#/components/schemas/DateTimeUpdatedAt"
      example:
        id: 1
        email: "example-account@example.com"
        plan_identifier: "teams-v1-monthly"
        created_at: "2015-09-18T23:04:37Z"
        updated_at: "2016-06-09T20:03:39Z"
    Zone:
      type: object
      description: Represents a DNS zone.
      required: ["id", "account_id", "name", "reverse", "secondary", "last_transferred_at", "active", "created_at", "updated_at"]
      properties:
        id:
          type: integer
        account_id:
          type: integer
        name:
          type: string
        reverse:
          type: boolean
          description: "Returns true for a reverse zone, false for a forward zone."
        secondary:
          type: boolean
          description: "Returns true for a secondary zone, false for a primary zone."
        last_transferred_at:
          type: ["string", "null"]
          format: "date-time"
          example: "2010-01-01T01:00:00Z"
          description: Returns the date the zone was last transferred. Used if it is a secondary zone.
        active:
          type: boolean
          description: "Returns true if DNS services are active for the zone. If false, DNS services are disabled and DNS records will not be resolved."
        created_at:
          $ref: "#/components/schemas/DateTimeCreatedAt"
        updated_at:
          $ref: "#/components/schemas/DateTimeUpdatedAt"
        records_count:
          type: integer
          description: The number of records in the zone. Returned only when retrieving a single zone.
        records_limit:
          type: integer
          description: "The record limit of the zone. Depending on your plan, records above it are either charged or cannot be added. Returned only when retrieving a single zone."
        records_overage:
          type: integer
          description: "The number of records above the limit, 0 when the zone is at or below its limit. Returned only when retrieving a single zone."
      example:
        id: 1
        account_id: 1010
        name: "example-alpha.com"
        reverse: false
        secondary: false
        last_transferred_at: null
        active: true
        created_at: "2015-04-23T07:40:03Z"
        updated_at: "2015-04-23T07:40:03Z"
    DateTimeCreatedAt:
      type: string
      format: "date-time"
      example: "2010-01-01T01:00:00Z"
      description: "A date-time value, representing when the entry was created, formatted as ISO 8601."
    Pagination:
      type: object
      required: ["current_page", "per_page", "total_entries", "total_pages"]
      properties:
        current_page:
          type: integer
        per_page:
          type: integer
        total_entries:
          type: integer
        total_pages:
          type: integer
      example:
        current_page: 1
        per_page: 30
        total_entries: 2
        total_pages: 1
    ZoneRecord:
      type: object
      description: A single DNS record in a zone.
      required: ["id", "zone_id", "parent_id", "name", "content", "ttl", "priority", "type", "regions", "system_record", "created_at", "updated_at"]
      example:
        id: 1
        zone_id: example.com
        parent_id: null
        name: ""
        content: "ns1.dnsimple-edge.com admin.dnsimple.com 1458642070 86400 7200 604800 300"
        ttl: 3600
        priority: null
        type: SOA
        regions: ["global"]
        system_record: true
        created_at: "2016-03-22T10:20:53Z"
        updated_at: "2016-10-05T09:26:38Z"
      properties:
        id:
          type: integer
          description: The unique identifier for the record.
        zone_id:
          type: string
          description: The unique identifier of the zone this record belongs to
        parent_id:
          type: ["integer", "null"]
          deprecated: true
          description: "Deprecated - the value is always null."
        name:
          type: string
          description: "The name of the record (e.g., \"www\" for www.example.com)."
        content:
          type: string
          description: "The content/value of the record (e.g., IP address for A records, hostname for CNAME records)."
        ttl:
          $ref: "#/components/schemas/TTL"
        priority:
          type: ["integer", "null"]
          description: The priority value for MX and SRV records. Lower values have higher priority.
          default: 0
        type:
          $ref: "#/components/schemas/ZoneRecordType"
        regions:
          type: array
          description: "The regions where this record is active. If empty, the record is active in all regions."
          items:
            $ref: "#/components/schemas/ZoneRecordRegion"
        system_record:
          type: boolean
          description: Returns true if a record is a system generated record and thus is not modifiable.
        created_at:
          $ref: "#/components/schemas/DateTimeCreatedAt"
        updated_at:
          $ref: "#/components/schemas/DateTimeUpdatedAt"
    ZoneRecordType:
      type: string
      description: The type of DNS record. Supported DNS record types are listed below. Note that some record types may only be available on specific plans.
      enum: ["A", "AAAA", "ALIAS", "CAA", "CNAME", "DNSKEY", "DS", "HINFO", "MX", "NAPTR", "NS", "POOL", "PTR", "SOA", "SPF", "SRV", "SSHFP", "TXT", "URL"]
    TTL:
      type: integer
      description: "The Time To Live (TTL) value for the entry, in seconds."
      minimum: 0
      default: 3600
    User:
      type: object
      required: ["id", "email", "created_at", "updated_at"]
      properties:
        id:
          type: integer
        email:
          type: string
        created_at:
          $ref: "#/components/schemas/DateTimeCreatedAt"
        updated_at:
          $ref: "#/components/schemas/DateTimeUpdatedAt"
      example:
        id: 1
        email: "example-user@example.com"
        created_at: "2015-09-18T23:04:37Z"
        updated_at: "2016-06-09T20:03:39Z"
    DateTimeUpdatedAt:
      type: string
      format: "date-time"
      example: "2010-01-01T01:00:00Z"
      description: "A date-time value, representing when the entry was last updated, formatted as ISO 8601."
    ZoneRecordRegion:
      type: string
      description: "The code of a region. `FRA` is retired. You can't assign a record to `FRA`, but a record that is already assigned to it keeps it until DNSimple moves the record to `AMS`."
      enum: ["global", "SV1", "ORD", "IAD", "AMS", "TKO", "SYD", "CDG", "FRA"]
  requestBodies:
    ZoneRecordUpdate:
      description: Zone record update attributes
      required: true
      content:
        application/json:
          schema:
            type: object
            properties:
              name:
                type: string
                description: "The record name, without the domain. The domain will be automatically appended. Use an empty string to create a record for the apex."
              content:
                type: string
              ttl:
                $ref: "#/components/schemas/TTL"
              priority:
                type: integer
              regions:
                type: array
                description: "Optional set of [regions](#ZoneRecordRegions)"
                items:
                  $ref: "#/components/schemas/ZoneRecordRegion"
              integrated_zones:
                type: array
                description: "Optional set of IDs identifying the zones where the record should be updated. If not specified, the record update will be applied to the DNSimple zone and all integrated zones that support the record type. If specified, \"dnsimple\" must be included to update the record in the DNSimple zone."
                items:
                  oneOf:
                    - type: integer
                    - type: string
                example: [1, 2, "dnsimple"]
            example:
              content: mxb.example.com
              ttl: 3600
              priority: 20
              regions: ["global"]
              integrated_zones: [1, 2, "dnsimple"]
  parameters:
    Zone:
      name: zone
      in: path
      required: true
      description: The zone name or id
      schema:
        type: string
    Account:
      name: account
      in: path
      required: true
      description: The account id
      schema:
        type: integer
    ZoneRecord:
      name: zonerecord
      in: path
      required: true
      description: The zone record id
      schema:
        type: integer
    SortZones:
      description: "The default sorting policy is by ascending `name`."
      name: sort
      style: form
      in: query
      required: false
      schema:
        type: string
        enum: ["id:asc", "id:desc", "name:asc", "name:desc"]
    SortZoneRecords:
      description: "The default sorting policy is by ascending `id`."
      name: sort
      style: form
      in: query
      required: false
      schema:
        type: string
        enum: ["id:asc", "id:desc", "name:asc", "name:desc", "content:asc", "content:desc", "type:asc", "type:desc"]
```
