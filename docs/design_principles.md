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
  true, and they stay on in production (section 5).
- **Handle each error.** No error goes away in silence.
- **Keep the control flow simple.** Use no recursion, and keep a function small. The projects measure
  this with a cognitive complexity of 15 or less, and a file has 500 lines or fewer.
- **Think about performance in the design.** Estimate the network, the disk, the memory and the CPU
  before you write code. [`performance/performance.md`](performance/performance.md) has the method.
- **Leave no technical debt.** Do it right the first time.

The sections below say how the projects apply TigerStyle to a server, and add what it does not
cover. When a section and TigerStyle disagree, ask the owner.

## 1. Thread per core: one event loop on each core

A server starts one event loop on each core that it uses. Each loop is one thread, and it serves its
own connections. This design has the name **thread-per-core**.

- **The loops share no data.** Each loop has its own memory, its own connections and its own
  sockets. No loop reads or writes what another loop can change.
- **The loops need no synchronization.** With no shared data there is nothing to protect. So the
  code has no lock, no condition, no semaphore, no atomic variable and no queue between threads. A
  second core then does not slow the first one. Code that needs one of these shares data: give the
  data to one loop.
- **What never changes is no shared state.** The start can write a value, such as the configuration,
  before the first loop runs. Each loop can then read it, because nobody writes it again.
- **What two loops both need is in the database, or comes in a message over a socket.** Two loops
  then work together as two servers do.
- **There is no other thread.** A thread beside the loops needs a lock or a queue to give them its
  work. Run the work on the loop.
- **All I/O is asynchronous.** The loop starts each operation and continues. It takes the result when
  the operation ends. This includes the disk, and the lookup of a name, which is easy to forget.
- **Operations leave in batches.** One system call starts many of them, and one gives many results.
- **One loop does many tasks: cooperative multitasking on a single thread.** A task runs until it
  waits. Then the loop continues another task, and comes back when the operation ends.
- **oruga writes the tasks that wait.** Zig 0.16 has no `async` that needs no stack. oruga, a
  generator that runs in the build, reads a function with awaits and writes its state machine. Use it
  when a function waits several times in a row. A part with a few states can have them written by hand.
- **A task gives the loop back only where it awaits.** Nothing stops a task from outside. So long work
  between two awaits holds up everyone else on that core. Put a bound on the work between two awaits.
  Cut a long job into parts, and give the loop back after each part.
- **An await is where shared state can change.** Between two awaits a task runs alone, so it needs no
  lock. After an await, read again what another task of the same loop can change.
- **A task keeps its data in memory of its own.** While it waits, another task can overwrite what it left
  in a shared buffer. On a server, a person could then get the answer to another person's request. A
  `threadlocal` variable is such a buffer, because all tasks of the thread use it.
- **Time is an event.** A pause before a second try is a deadline that the loop waits for, and never
  a sleep.

A program can run on one loop at first. Its design document then says so, and the code must not
prevent a second loop.

The start of a program is an exception. It can read files and wait, because it serves nobody yet.

The lint rule `threads_and_locks` refuses threads, locks and calls that wait. A test can have a
thread, so a project leaves its tests out of the rule. The rule `global_state` refuses a
variable that all threads share, and `thread_local` refuses a `threadlocal` one. Neither rule can see a
shared buffer that is a field of a struct, so a test must look for that one.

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
- A critical path copies nothing that it can read in place. A critical path is the code that runs for
  each request, record or byte.
  - Parse a message where the network put it, and give the parts as slices of that buffer.
  - Write an answer once, into the buffer that the socket sends.
  - A copy needs a reason, such as bytes that must outlive their buffer. A comment names it.

The lint rules `forbidden_references`, `magic_numbers` and `unbounded_loop` check this.

## 4. Hot code uses vectors

A vector instruction (SIMD) does one operation on 16 bytes or more at once. Use vectors where a
loop reads or writes many bytes: a search, a check, a checksum, an encoder or a decoder.

- Look in the owner's libraries first. Many of these loops are there, and they are measured.
- Measure before and after. A loop that is not hot, or that has a few bytes, stays scalar.
- Keep the scalar form. It is the reference, and a test holds both forms to the same result.
- [`performance/performance_hardware.md`](performance/performance_hardware.md) has the rules for
  vectors, and [`performance/performance_zig.md`](performance/performance_zig.md) what Zig does.

## 5. A doubt fails closed

- An assertion is for an error of the programmer. It stays on in production.
- Input from outside never reaches an assertion. It gives an error with a name.
- When a check cannot decide, the answer is no: an error, and never a result that can be wrong.

## 6. What must never fail has a proof

A test checks the cases that someone thought of. A proof covers all of them, inside its limits. Use
one where a fault loses data, opens access or breaks a promise to a user.

| Question | Tool | Example |
| --- | --- | --- |
| Can machines or steps in some order break the rule? | TLA+ | a log that several machines copy, a token that works once |
| Does this function hold for each input, up to a length? | sapo, a model checker for Zig | a parser, a check of UTF-8 |
| Does this algorithm hold at each size? | Lean | a search in linear time, a protocol with any number of members |

- Write the code, make it work, and measure it. Then model the design that stayed.
- Keep the model and the code together: a change of one changes the other in the same pull request.
- A rule that deletes data, or that lets a commit return, needs its proof before anyone relies on it.
- Code with a simple rule and a small risk needs tests alone. Say in the design document what has a
  proof, and what does not.

pepegrillo's `tla` and `lean` tools run the models and the proofs from a project's build.

## 7. No secret in clear

No log line, error message or console shows a password, a token, a key or an address that holds
one. Store the digest of a secret when the program only compares it.

## 8. Use the owner's libraries first

Before you call the standard library or another package for I/O, name lookup, HTTP, a database or
cryptography, look for a library of the owner that does it. The project's `CLAUDE.md` lists them.
A new dependency needs the owner's word.

## 9. Code of one domain is in one folder

A domain is one thing that the product knows, such as users or invoices. Its folder holds all of its
layers, so a reader finds everything about users in one place.

- The end of a file name is its layer: `user_routes.zig` speaks HTTP, `user_service.zig` holds the
  rules, and `user_store.zig` keeps the records.
- Calls go one way: routes, then service, then store.

The lint rule `forbidden_references` holds the direction of the calls.

## 10. Code in another language has its own file

SQL, HTML, CSS, JavaScript and shell are never strings in Zig. Each one is a file with its own
extension, in the folder of its domain, and the build puts it into the program.

- A linter, a formatter, a security scanner and an editor can then read it. None of them reads a
  string in Zig.
- One SQL file holds one statement. It takes its values as parameters, and never as text that the
  program joins to it.
- A template engine that escapes each value writes the HTML.
- A short fragment in a test may stay in the test.

## 11. A name says what the thing is

- **Use the standard term.** Before you name a thing, look up its term in PostgreSQL, nginx, the RFC
  or the operating system, and use that one. Write `idle_timeout_ns`, and not `silence_ns`. Write
  `SubscriptionEvent`, and not `SubscriptionNews`. Make up a word only when no term exists, and define
  it where you declare it.
- **A person who uses the product reads its texts, so write them as common products do.** This
  covers a screen, an error, the help of a command and an email. Write "Read-only", and not "It takes
  reads alone". Write "Unexpected argument: x", and not "This command takes no word x here".
- **Simplified Technical English is for documents and comments.** Its short list of verbs makes a
  screen or an error sound strange.
- **A review asks about each new name and each new text: is there a standard term for this?**
- Use words that a reader outside the project knows.
- A name does not repeat the module that it is read through. Write `stripe.Client`, and not
  `stripe_client.StripeClient`.
- [`api.md`](api.md) holds the rules for the names of a public API.

The lint rule `standard_terms` reports a name that holds one of a list of made-up words, and gives the
standard terms. The rule `denied_words` reports a phrase in the texts that a project lists. A list
finds only what someone wrote before, so the review stays the main check.

## 12. A test proves that it can fail

Break the code on purpose, and confirm that a test fails. A check that no change can break is no
check.
