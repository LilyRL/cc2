# cc2

A work in progress C compiler in Zig, following 'Writing a C Compiler' by Nora
Sandler ([link](https://norasandler.com/book/)).

Currently implemented (up to chapter 13):
- [X] Lexing
- [X] Preprocessing
- [X] Parsing
- [X] Analysis (typechecking, resolving identifiers, etc.)
- [X] IR
- [X] Assembly generation and fixups
- [ ] Debugger
- [ ] Rewritten test harness
    - [X] Multithreading
    - [ ] Fuzz testing
    - [ ] Additional tests for extra features like preprocessor and builtin functions

If you're wondering where cc1 is, it's [here](https://github.com/LilyRL/my-c-compiler).

## Hosting

Main git host is [git.lilyrl.com](https://git.lilyrl.com/~lily/cc2).

Tickets at [todo.lilyrl.com](https://todo.lilyrl.com/~lily/cc2).

Source is mirrored at [github.com](https://github.com/LilyRL/cc2).
