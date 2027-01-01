Write a function that interprets the small language described here. It takes the text of a program and returns the result. The file `program.tiny` is an example.

```
program    = statement*
statement  = name "=" expression ";"
           | "print" expression ";"
           | "if" "(" expression ")" block ( "else" block )?
           | "while" "(" expression ")" block
block      = "{" statement* "}"
expression = sum ( ( "<" | ">" | "==" | "!=" ) sum )?
sum        = product ( ( "+" | "-" ) product )*
product    = unary ( ( "*" | "/" | "%" ) unary )*
unary      = "-" unary | number | name | "(" expression ")"
```

- Names are lower case letters, numbers are digits. Spaces and newlines only separate tokens. `#` starts a comment that lasts to the end of the line.
- Every value is an integer. A variable that was never set is 0. There is one scope, a block does not make a new one.
- Operators of the same kind group from the left. `/` rounds towards zero and `%` has the sign of the left side.
- A comparison is 1 when it holds and 0 when it does not. A condition holds when it is not 0.

The result is a record `{output, variables}`: a list of the printed integers in order, and a list of `{name, value}` with every variable that was set at least once, in alphabetical order with its final value.

The program you write returns the function, it is called with other programs than the example.
