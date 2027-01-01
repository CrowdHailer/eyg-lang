Write a function that merges overlapping intervals.
An interval is a record `{from, to}` of integers with `from` not larger than `to`. Intervals that share a point, such as 1 to 3 and 3 to 5, are merged. Intervals that do not share a point, such as 1 to 3 and 4 to 5, stay apart.
The program returns the function. It takes a list of intervals in any order, and returns the merged intervals ordered by `from`.
