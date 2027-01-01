A number is valid by the Luhn check if, after doubling every second digit from the right (not the last digit itself) and subtracting 9 from any result above 9, the sum of the digits is a multiple of 10.
Check `4539148803436467`, `8273123273520569`, `79927398713` and `0`. Return a list of booleans, `True({})` or `False({})`, in that order.
