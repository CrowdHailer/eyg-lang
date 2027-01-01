This is 24 separate problems. Solve them all in one program that returns a record with the result of each, the fields are `{caesar, balanced_brackets, collatz, count_primes, csv_line, day_of_week, from_roman, to_roman, hexadecimal, inner_join, integer_sqrt, look_and_say, luhn, matrix_multiply, max_subarray, mod_pow, pascal_row, popcount, run_length, spiral, title_case, transpose, triangles, word_frequency}`. Where a problem says to return a value, that is the value of its field.

## caesar

Apply a Caesar cipher to `Hello, World! xyz`, moving each letter forward 7 places in the alphabet and wrapping from z to a.
Keep the case of letters and leave every other character unchanged. Return the string.

## balanced_brackets

For each of these strings say whether its brackets `()[]{}` are balanced and correctly nested:

1. `([]{})`
2. `([)]`
3. `((`
4. the empty string
5. `}{`
6. `{[()()]}`

Return a list of booleans, `True({})` or `False({})`, in that order.

## collatz

A Collatz sequence starts at a positive integer n. If n is even the next term is n / 2, otherwise it is 3n + 1. It stops at 1.
Find the starting number below 200 with the longest sequence, the smallest one if there is a tie.
Return a record `{start, length}` of integers, the length counts every term including the start and the final 1.

## count_primes

Return how many prime numbers are less than 500.

## csv_line

Parse this single line of CSV into its fields. A quoted field can contain commas and writes a double quote as two double quotes.

    7,"Smith, John","the ""big"" one",,end

Return a list of strings.

## day_of_week

Work out the day of the week for the dates 2000-01-01, 1969-07-20 and 2024-02-29.
Return a list of the full English names, for example `Monday`, in that order.

## from_roman

Convert the Roman numerals MCMXCIV, XLII, CDXLIV and MMXXVI to integers. Return a list of integers in that order.

## to_roman

Convert the integers 1994, 3549, 444 and 8 to Roman numerals. Return a list of strings in that order.

## hexadecimal

Write the integers 48879, 255, 4096 and 0 in lower case hexadecimal without a prefix. Return a list of strings in that order.

## inner_join

Users by id: 1 is Ada, 2 is Ben, 3 is Cleo.
Orders as user id and amount: (3, 250), (1, 40), (3, 15), (1, 60).
Return a list of records `{name, total}` with the total amount ordered by each user, in order of user id. A user without orders has a total of 0.

## integer_sqrt

Return the largest integer whose square is less than or equal to 90000000012345.

## look_and_say

The look-and-say sequence starts 1, 11, 21, 1211, 111221, each term describes the runs of digits in the one before. Return the 8th term as a string.

## luhn

A number is valid by the Luhn check if, after doubling every second digit from the right (not the last digit itself) and subtracting 9 from any result above 9, the sum of the digits is a multiple of 10.
Check `4539148803436467`, `8273123273520569`, `79927398713` and `0`. Return a list of booleans, `True({})` or `False({})`, in that order.

## matrix_multiply

Multiply the 2x3 matrix [[1, 2, 3], [4, 5, 6]] by the 3x2 matrix [[7, 8], [9, 10], [11, 12]].
Return the product as a list of rows, each a list of integers.

## max_subarray

Return the largest sum of any non-empty contiguous run of this list:

    -2, 1, -3, 4, -1, 2, 1, -5, 4, 3, -9, 6

## mod_pow

Return 7 to the power of 222 modulo 1000003.

## pascal_row

The first row of Pascal's triangle, row 0, is `[1]`. Return row 12 as a list of integers.

## popcount

Return a list with the number of 1 bits in the binary form of each of 0, 1, 255, 1023 and 1000000.

## run_length

Run-length encode the string `aaabccddddde` by writing the length of each run followed by its character. For example `aab` becomes `2a1b`. Return the string.

## spiral

Write the integers 1 to 16 in a 4x4 grid, row by row. Return them as a list in clockwise spiral order, starting at the top left and moving right.

## title_case

Change `the qUICK brown foX jumps` so that the first letter of each word is upper case and every other letter is lower case. Return the string.

## transpose

Transpose the matrix [[1, 2, 3], [4, 5, 6]]. Return a list of rows, each a list of integers.

## triangles

Return how many right-angled triangles have integer sides and a perimeter of exactly 120. Count each triangle once.

## word_frequency

Find the most frequent word in this text, ignoring case and punctuation:

    The cat sat on the mat. The dog, seeing the cat, sat by the door!

Return a record `{word, count}` with the word in lower case.
