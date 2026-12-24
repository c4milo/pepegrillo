# Design principles

This guide holds the principles that the programs and the libraries of these projects share. It is
for anyone, person or agent, who designs or changes one of them. A project's `CLAUDE.md` names what
is special to the project: its libraries, its limits and its decisions.

Read this guide before you add a part to a program. When a change needs an exception, ask the owner
first, and write the exception and its reason in the project's design document.

## The base: TigerStyle

All the code follows TigerStyle, which is TigerBeetle's
[`docs/TIGER_STYLE.md`](https://github.com/tigerbeetle/tigerbeetle/blob/main/docs/TIGER_STYLE.md).
Read it first. Its design goals are safety, performance and developer experience, in that order.
These of its rules shape a design the most:

- **Put a limit on everything.** Each loop and each queue has an upper bound (section 3).
- **Allocate at the start, and never after it** (section 3).
- **Assert.** A function has about two assertions. They check what must be true and what must not be
  true, and they stay on in production (section 4).
- **Handle each error.** No error goes away in silence.
- **Keep the control flow simple.** Use no recursion, and keep a function small. The projects measure
  this with a cognitive complexity of 15 or less, and a file has 500 lines or fewer.
- **Think about performance in the design.** Estimate the network, the disk, the memory and the CPU
  before you write code. [`performance/performance.md`](performance/performance.md) has the method.
- **Leave no technical debt.** Do it right the first time.

The sections below say how the projects apply TigerStyle to a server, and add what it does not
cover. When a section and TigerStyle disagree, ask the owner.

## 1. One event loop on each core

A server starts one event loop on each core that it uses. Each loop is one thread, and it serves its
own connections.

- **The loops share nothing.** Each loop has its own memory, its own connections and its own
  sockets. Thus no loop needs a lock, and a second core does not slow the first one.
- **There is no other thread.** A thread beside the loops needs a lock or a queue to give them its
  work. Run the work on the loop.
- **Nothing blocks a loop.** The loop starts each operation on the network and continues. It takes
  the result when the operation ends. This includes the lookup of a name, which is easy to forget.
- **Time is an event.** A pause before a second try is a deadline that the loop waits for, and never
  a sleep.

A program can run on one loop at first. Its design document then says so, and the code must not
prevent a second loop.

The start of a program is an exception. It can read files and wait, because it serves nobody yet.

The lint rule `threads_and_locks` refuses threads, locks and calls that wait. A test can have a
thread, so a project leaves its tests out of the rule.

## 2. The rules own no I/O

Keep the rules of a protocol or a product apart from the sockets, the files, the clock and the
source of random bytes. The caller gives them the time, the bytes and the random numbers.

- The same input then gives the same output. A test needs no network and no pause.
- A simulator can drive the rules through each order of events.

The lint rule `forbidden_references` holds a directory to this.

## 3. Memory has a bound, and the start allocates it

- A program allocates its memory at the start, and nothing after that. A library allocates nothing:
  the caller owns the storage.
- Each queue, table, buffer and loop has a bound. The bound is a constant with a name in a file of
  limits.
- Decide what happens at the bound: refuse the work, drop it with a log line, or wait. Never grow.

The lint rules `forbidden_references`, `magic_numbers` and `unbounded_loop` check this.

## 4. A doubt fails closed

- An assertion is for an error of the programmer. It stays on in production.
- Input from outside never reaches an assertion. It gives an error with a name.
- When a check cannot decide, the answer is no: an error, and never a result that can be wrong.

## 5. No secret in clear

No log line, error message or console shows a password, a token, a key or an address that holds
one. Store the digest of a secret when the program only compares it.

## 6. Use the owner's libraries first

Before you call the standard library or another package for I/O, name lookup, HTTP, a database or
cryptography, look for a library of the owner that does it. The project's `CLAUDE.md` lists them.
A new dependency needs the owner's word.

## 7. Code of one domain is in one folder

A domain is one thing that the product knows, such as users or invoices. Its folder holds all of its
layers, so a reader finds everything about users in one place.

- The end of a file name is its layer: `user_routes.zig` speaks HTTP, `user_service.zig` holds the
  rules, and `user_store.zig` keeps the records.
- Calls go one way: routes, then service, then store.
- SQL and HTML are files of their own, and never strings in Zig. Other tools can then read them.

The lint rule `forbidden_references` holds the direction of the calls.

## 8. A name says what the thing is

- Use words that a reader outside the project knows.
- A name does not repeat the module that it is read through. Write `stripe.Client`, and not
  `stripe_client.StripeClient`.
- [`api.md`](api.md) holds the rules for the names of a public API.

## 9. A test proves that it can fail

Break the code on purpose, and confirm that a test fails. A check that no change can break is no
check.
