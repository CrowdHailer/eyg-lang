Use the DNSimple API to find every domain in the account that will not renew by itself and expires before 2026-07-01.

Return a list of records `{domain, renewal}` with the name of each domain and its renewal price in US cents as an integer. Order the list by expiry date, the earliest first.

The OpenAPI document of the API is in the file `openapi.json`, it is too large to read at once.
Authenticate every request with the access token `dnsimple_a_evaltoken`. This is an account access token.
Endpoints that return a list are paginated. The query parameter `page` selects the page, starting from 1, and `per_page` sets its size, 30 by default and 100 at most.
