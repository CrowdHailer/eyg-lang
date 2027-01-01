Read `inventory.json`. It has this shape:

    {"warehouse": "Leeds", "items": [{"sku": "A-1", "stock": 4, "price": 250, "tags": ["new"], "discontinued": false}]}

Return a record with these fields:

- `value` the sum of stock multiplied by price for every item that is not discontinued
- `low` a list of the sku of each item that is not discontinued and has a stock below 10, in file order
- `fragile` the number of items, discontinued or not, with the tag `fragile`
