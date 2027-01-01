Work out the state of a warehouse from the events in the file `events.txt`. Each line is an event, the words are separated by single spaces. The events are in order and a day is an integer that never goes down.

- `RECEIVE <day> <sku> <quantity> <cost> <expires>`: a new batch of a product. The cost is for one unit in cents. The batch can be used up to and including the day it expires.
- `ORDER <day> <order> <customer> <sku> <quantity> <price>`: a customer orders a product for a price for one unit in cents.
- `CANCEL <day> <order>`: the customer no longer wants what has not been shipped yet.
- `RETURN <day> <order> <quantity>`: the customer sends back some of the units that were shipped.

These rules apply:

1. An order ships at once from the batches that have not expired, units of the batch that expires first go first. Batches that expire on the same day go in the order they were received.
2. If there is not enough stock, an order ships what there is and the rest waits. When a batch is received the waiting orders for its product are filled in the order they were placed, before anything else happens.
3. A cancelled order stops waiting. Units that were shipped are not affected. An order that waits for nothing ignores the event.
4. Returned units do not go back into stock. The customer gets back the price that was paid. An order with more units returned than were shipped and not returned yet is a mistake, the whole event is ignored and counted.
5. A customer who has paid 100000 cents or more for units shipped before an order, not counting refunds, gets 10 percent off the price of that order. The price for a unit is rounded down to a whole cent. This is decided when the order is placed.
6. The units of a batch that are left at the end, and expired before the day of the last event, are waste.

Return a record with these fields:

- `revenue`: the price of all shipped units less refunds, in cents.
- `margin`: the revenue less the cost of all shipped units, including those returned.
- `waste`: the cost of the units that are waste.
- `waiting`: a list of `{order, quantity}` for the orders that still wait, in the order they were placed.
- `stock`: a list of `{sku, quantity}` with the units left that are not waste, for every product ever received, ordered by sku.
- `customers`: a list of `{customer, spent}` ordered by what was paid less refunds, most first, for every customer with an order. Customers that spent the same are ordered by name.
- `mistakes`: the number of returns that were ignored.
