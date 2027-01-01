Process the commands in `transactions.txt` from top to bottom:

- `open NAME AMOUNT` creates an account, rejected if the name already has one
- `deposit NAME AMOUNT`
- `withdraw NAME AMOUNT` rejected if the balance is too low
- `transfer FROM TO AMOUNT` rejected if the balance of FROM is too low or if FROM and TO are the same

Any command using an account that does not exist is rejected, as is a negative amount. A rejected command changes nothing.
Return a record `{accounts, rejected}` where accounts is a list of `{name, balance}` in the order they were opened and rejected is the number of rejected commands.
