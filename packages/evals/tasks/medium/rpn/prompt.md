Evaluate these expressions in reverse Polish notation, tokens are separated by spaces:

1. `3 4 + 2 *`
2. `5 1 2 + 4 * + 3 -`
3. `1 +`
4. `20 4 / 0 /`
5. `1 2`

Return a list with `Ok(value)` for each valid expression. Return `Error("stack")` if an operator has too few operands or if more than one value is left at the end, and `Error("zero")` for a division by zero.
