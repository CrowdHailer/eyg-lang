Write a function that works out the values of a spreadsheet. It takes the text of a spreadsheet, the file `sheet.txt` is an example. The text has a cell on each line as `<cell> = <content>`, for example `B2 = A1 + 2`. Blank lines are ignored. A cell is a letter from A to Z followed by a row number from 1. Cells can use cells that are on later lines.

The content is an expression:

```
expression = product ( ( "+" | "-" ) product )*
product    = atom ( ( "*" | "/" ) atom )*
atom       = "-"? digits | cell | "(" expression ")" | function "(" cell ":" cell ")"
function   = "SUM" | "MIN" | "MAX" | "COUNT"
```

- Spaces have no meaning. Operators of the same kind group from the left. `/` divides integers and rounds towards zero.
- A range such as `A1:B3` is every cell in the rectangle with these corners, the first is the top left. Functions ignore the cells of the range that are not in the text. `COUNT` is the number of cells in the range that are in the text, and does not use their values. `SUM` of no cells is 0. There is always at least one cell for `MIN` and `MAX`.

An expression can have an error instead of a value:

- `Missing({})` when it uses a cell, other than in a range, that is not in the text.
- `Divide({})` when it divides by 0.
- `Cycle({})` for every cell that depends on itself, directly or through other cells.
- A cell that uses a cell with an error has the same error. When an expression has more than one error it has the one that is found first from left to right, but an operand comes before the division it is part of.

A cell outside of a cycle that uses a cell in a cycle also has the error `Cycle({})`.

The result is a list of `{cell, value}` in the order of the text, where `value` is `Ok(integer)` or `Error(reason)`.

The program you write returns the function, it is called with other spreadsheets than the example.
