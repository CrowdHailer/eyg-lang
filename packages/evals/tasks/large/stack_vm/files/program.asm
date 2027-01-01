; A few routines that use every instruction.

  PUSH 48
  PUSH 18
  CALL gcd        ; 6
  PRINT

  PUSH 6
  CALL factorial  ; 720
  DUP
  PRINT
  STORE total

  ; primes below 30
  PUSH 2
  STORE n
next_prime:
  LOAD n
  PUSH 30
  LT
  JZ primes_done
  LOAD n
  CALL is_prime
  JZ skip
  LOAD n
  PRINT
  LOAD total
  LOAD n
  ADD
  STORE total
skip:
  LOAD n
  PUSH 1
  ADD
  STORE n
  JMP next_prime
primes_done:
  LOAD total
  PRINT

  ; the digits of a number from the last
  PUSH -907
  STORE n
digits:
  LOAD n
  PUSH 10
  MOD
  PRINT
  LOAD n
  PUSH 10
  DIV
  DUP
  STORE n
  NOT
  JZ digits

  ; leave something behind
  PUSH 3
  PUSH 4
  PUSH 5
  SWAP
  OVER
  POP
  LOAD unset
  HALT
  PRINT           ; never reached

gcd:              ; b a -> gcd
  DUP
  JZ gcd_done
  SWAP
  OVER
  MOD
  JMP gcd
gcd_done:
  POP
  RET

factorial:        ; n -> n!
  DUP
  PUSH 2
  LT
  JZ factorial_more
  POP
  PUSH 1
  RET
factorial_more:
  DUP
  PUSH 1
  SUB
  CALL factorial
  MUL
  RET

is_prime:         ; n -> 1 or 0
  STORE p
  PUSH 2
  STORE d
try:
  LOAD p
  LOAD d
  DUP
  MUL
  LT              ; p < d * d
  JZ divide
  PUSH 1
  RET
divide:
  LOAD p
  LOAD d
  MOD
  PUSH 0
  EQ
  JZ no_factor
  PUSH 0
  RET
no_factor:
  LOAD d
  PUSH 1
  ADD
  STORE d
  JMP try
