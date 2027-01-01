Write a function that runs programs for a small stack computer. It takes the text of a program and returns the result. The file `program.asm` is an example.

Each line of the text holds at most one label or one instruction. `;` starts a comment that lasts to the end of the line. Blank lines and spaces around the code are ignored. A label is a name followed by `:`, it stands for the next instruction.

The machine has a stack of integers, named variables that start at 0, and a stack of return addresses. In this list `a` is the value on top of the stack and `b` the value under it, both are removed when they are used.

| Instruction | Effect |
|---|---|
| `PUSH n` | push the integer n, it can be negative |
| `POP` | remove the top value |
| `DUP` | push another copy of the top value |
| `SWAP` | swap the top two values |
| `OVER` | push another copy of the second value, nothing is removed |
| `ADD` `SUB` `MUL` | push b + a, b - a or b * a |
| `DIV` `MOD` | push the quotient or remainder of b divided by a. The quotient is rounded towards zero and the remainder has the sign of b |
| `EQ` `LT` | push 1 if b = a, or b < a, otherwise 0 |
| `NOT` | push 1 if a is 0, otherwise 0 |
| `LOAD x` | push the value of the variable x |
| `STORE x` | remove the top value and keep it in the variable x |
| `JMP label` | continue at the label |
| `JZ label` | remove the top value and continue at the label if it is 0 |
| `CALL label` | continue at the label, `RET` returns to the instruction after this one |
| `RET` | return from the last `CALL` |
| `PRINT` | remove the top value and add it to the output |
| `HALT` | stop the machine |

The result is a record `{output, steps, stack}`: a list of the printed integers in order, the number of instructions that were executed including the `HALT`, and the values left on the stack from the top down.

The program you write returns the function, it is called with other programs than the example.
