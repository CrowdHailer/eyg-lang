Each line of `access.log` looks like this, the last two numbers are the status code and the size in bytes:

    10.0.0.7 - - [04/Jan/2026] "GET /about HTTP/1.1" 200 5120

Return a record with these fields:

- `requests` the number of lines
- `errors` the number of requests with a status of 400 or above
- `bytes` the total size of all requests
- `busiest` the path with the most requests, the alphabetically first one if there is a tie
