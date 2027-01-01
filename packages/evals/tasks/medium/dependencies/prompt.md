Each line of `tasks.txt` has the name of a task and the tasks that must be done before it, for example `deploy: build test`.
Return a list of every task in an order where each comes after everything it depends on.
When more than one task is ready always take the alphabetically first one.
