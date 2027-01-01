This is 15 separate problems. Solve them all in one program that returns a record with the result of each, the fields are `{access_log, bowling, dependencies, game_of_life, infix_calculator, knapsack, levenshtein, maze, parse_duration, poker, rpn, sales_csv, shortest_path, template, text_wrap}`. Where a problem says to return a value, that is the value of its field.

## access_log

Each line of `access.log` looks like this, the last two numbers are the status code and the size in bytes:

    10.0.0.7 - - [04/Jan/2026] "GET /about HTTP/1.1" 200 5120

Return a record with these fields:

- `requests` the number of lines
- `errors` the number of requests with a status of 400 or above
- `bytes` the total size of all requests
- `busiest` the path with the most requests, the alphabetically first one if there is a tie

## bowling

Score these games of ten-pin bowling, each is a list of the pins knocked down by every ball:

1. 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10
2. 9, 0, 9, 0, 9, 0, 9, 0, 9, 0, 9, 0, 9, 0, 9, 0, 9, 0, 9, 0
3. 10, 7, 3, 9, 0, 10, 0, 8, 8, 2, 0, 6, 10, 10, 10, 8, 1

A strike, 10 with the first ball of a frame, also scores the next two balls. A spare, 10 with both balls of a frame, also scores the next ball. The tenth frame has up to three balls when it starts with a strike or is a spare.
Return the list of total scores.

## dependencies

Each line of `tasks.txt` has the name of a task and the tasks that must be done before it, for example `deploy: build test`.
Return a list of every task in an order where each comes after everything it depends on.
When more than one task is ready always take the alphabetically first one.

## game_of_life

Conway's Game of Life is played on a grid. In each generation every cell looks at its eight neighbours.
A live cell survives with two or three live neighbours, a dead cell becomes alive with exactly three, every other cell is dead.
Cells outside the grid are always dead. Live cells are written `#` and dead cells `.`:

    .......
    ..#....
    ...#...
    .###...
    .......
    .......

Return the grid after 4 generations as a list of strings, one for each row.

## infix_calculator

Evaluate these expressions using integers. Multiplication and division bind more tightly than addition and subtraction, operators of the same precedence are applied from left to right, and brackets override both. Division is exact in every case.

1. `2 + 3 * 4`
2. `(2 + 3) * 4`
3. `100 - 20 - 5 * (6 - 2)`
4. `2 * (3 + 4) - 18 / (1 + 2) / 2`
5. `((7))`

Write one evaluator that takes an expression as a string and use it for all of them. Return the list of results.

## knapsack

A bag holds a weight of at most 26. These items are available once each, written as (weight, value):

    (12, 24), (7, 13), (11, 23), (8, 15), (9, 16)

Return the largest total value that fits in the bag.

## levenshtein

The Levenshtein distance is the smallest number of single character insertions, deletions and substitutions that turn one string into another.
Return a list with the distance for each of these pairs, in order:

1. `kitten` and `sitting`
2. `flaw` and `lawn`
3. the empty string and `abc`
4. `intention` and `execution`

## maze

In `maze.txt` the character `#` is a wall, `.` is open, `S` is the start and `E` is the end. You can move up, down, left and right.
Return the smallest number of moves from S to E.

## parse_duration

Write a parser for durations such as `1h30m15s`. The units are `h`, `m` and `s`, each is optional but at least one is needed, they must be in that order and each has a whole number before it.
Return a list with the result for `1h30m15s`, `45m`, `2h5s`, `90`, `5m1h` and the empty string, in that order. Each result is `Ok(seconds)` or `Error({})`.

## poker

Each line of `hands.txt` has two poker hands of five cards separated by ` | `. A card is a rank from `23456789TJQKA` followed by a suit from `CDHS`.
From low to high hands are: high card, pair, two pairs, three of a kind, straight, flush, full house, four of a kind, straight flush.
Between hands of the same kind compare the ranks, those that appear most often first and then from high to low. Aces are always high. Suits never matter. There are no ties.
Return the list of winners as the integer 1 or 2, one for each line.

## rpn

Evaluate these expressions in reverse Polish notation, tokens are separated by spaces:

1. `3 4 + 2 *`
2. `5 1 2 + 4 * + 3 -`
3. `1 +`
4. `20 4 / 0 /`
5. `1 2`

Return a list with `Ok(value)` for each valid expression. Return `Error("stack")` if an operator has too few operands or if more than one value is left at the end, and `Error("zero")` for a division by zero.

## sales_csv

The file `sales.csv` has a header line and the columns date, region, item, quantity and price.
The revenue of a line is quantity multiplied by price.
Return a list of records `{region, revenue}` with the total revenue of each region, highest revenue first.

## shortest_path

Each line of `graph.txt` is an undirected edge: two nodes and the distance between them, for example `A B 4`.
Find the shortest path from A to G. Return a record `{distance, path}` where path is the list of node names from A to G.

## template

Fill in the template `letter.txt`. A placeholder is a name in double braces such as `{{name}}`. The file `values.txt` has lines of `name=value`.
Replace each placeholder with its value, leave a placeholder without a value as it is.
Return the finished text, including its final newline.

## text_wrap

Wrap this paragraph so that each line has as many words as possible without being longer than 24 characters, words are separated by a single space:

    EYG is a small language where every side effect is explicit and programs can be stored, hashed and moved between computers.

Return the lines as a list of strings.
