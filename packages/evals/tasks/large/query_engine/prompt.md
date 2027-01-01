Write a query engine for the small language described here. Run each query in the file `queries.sql`, one for each line, on the tables in the directory. A table `orders` is the file `orders.csv`. The first line of a table has the names of its columns. No value in a table has a comma or a quote.

```
query     = "SELECT" items "FROM" table join? where? group? order? limit?
items     = item ( "," item )*
item      = column | "COUNT(*)" | "SUM(" column ")" | "MIN(" column ")" | "MAX(" column ")"
join      = "JOIN" table "ON" column "=" column
where     = "WHERE" condition ( "AND" condition )*
condition = column ( "=" | "!=" | "<" | ">" ) ( number | "'" text "'" )
group     = "GROUP BY" column
order     = "ORDER BY" item "DESC"?
limit     = "LIMIT" number
```

- Keywords are always in upper case. There is a space between tokens, apart from around `,` and within `COUNT(*)` and the like, as in the grammar. Text in quotes can have spaces.
- A column is written as `name`, or `table.name` when there is a join. Names are in lower case.
- A join is every pair of a row of the first table and a row of the second for which the two columns are equal, in the order of the first table and then the second.
- A column is compared with a number as an integer, and with text as text. `<` and `>` are only used with numbers.
- Without a group but with a function such as `COUNT(*)` there is a single row for all of the rows found. With a group there is a row for each value of the column, in the order that they are first seen, and a column that is not in a function is the one of the group.
- `SUM`, `MIN` and `MAX` work on integers. They are never used on no rows, but a `COUNT(*)` can be 0.
- The item to order by is also one of the items selected. It is ordered by number if every value is an integer, otherwise by text in the order of the bytes. Rows that are equal stay in the same order, this is also true for `DESC`.

Return a list with the result of each query. A result is a list of rows and a row is a list of strings, integers are written in decimal.
